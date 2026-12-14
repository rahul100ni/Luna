import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/services/admin_auth_service.dart';
import '../../core/services/deepseek_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/telemetry_service.dart';
import '../../core/theme/luna_tokens.dart';
import 'admin_pin_ui.dart';

enum _AiKeyConfigState {
  checking,
  configured,
  notConfigured,
  unableToCheck,
}

// ── Firebase Realtime Database REST endpoints ────────────────────────────────
const _dbBase =
    'https://luna-8ce40-default-rtdb.asia-southeast1.firebasedatabase.app/luna/versions';

class VersionManagerScreen extends StatefulWidget {
  // Older listings use the ARM64 alias. A split installation must stay on
  // its own ABI to keep the Android version code unchanged on rollback.
  static String apkUrlForAbi(String url, Abi abi) {
    const base = 'https://github.com/rahul100ni/Luna/releases/download/';
    if (!url.startsWith(base)) return url;
    final parts = url.substring(base.length).split('/');
    if (parts.length != 2) return url;
    final version = RegExp(r'^(?:stable-|v)(\d+\.\d+\.\d+(?:\.\d+)?)$')
        .firstMatch(parts.first)
        ?.group(1);
    if (version == null ||
        !{
          'Luna-v$version.apk',
          'Luna-arm64-v8a.apk',
          'Luna-armeabi-v7a.apk',
          'Luna-x86_64.apk'
        }.contains(parts.last)) {
      return url;
    }
    final v = version.split('.').map(int.parse).toList();
    if (v[0] < 1 || (v[0] == 1 && (v[1] < 2 || (v[1] == 2 && v[2] < 24)))) {
      return url;
    }
    final split = switch (abi) {
      Abi.androidX64 => 'x86_64',
      Abi.androidArm => 'armeabi-v7a',
      Abi.androidArm64 => 'arm64-v8a',
      _ => null,
    };
    if (split != null &&
        !(abi == Abi.androidArm64 && parts.last == 'Luna-v$version.apk')) {
      return '$base${parts.first}/Luna-$split.apk';
    }
    return url;
  }

  final PhaseColors colors;
  final VoidCallback onClose;
  final String? installedVersionOverride;

  @visibleForTesting
  static http.Client? rtdbClientOverride;

  const VersionManagerScreen({
    super.key,
    required this.colors,
    required this.onClose,
    this.installedVersionOverride,
  });

  @override
  State<VersionManagerScreen> createState() => _VersionManagerScreenState();
}

class _VersionManagerScreenState extends State<VersionManagerScreen> {
  List<_VersionEntry> _versions = [];
  bool _loading = true;
  bool _timedOut = false;
  String? _error;

  // Admin Mode state (unlocked via central backend verification)
  bool _isAdmin = false;
  int _tapCount = 0;
  DateTime? _lastTapTime;
  bool _verifyingAdminAuth = false;

  // Telemetry state
  TokenMetrics _metrics = TokenMetrics.empty();
  bool _loadingMetrics = false;

  // Remote API Key state
  final _apiKeyCtrl = TextEditingController();
  bool _loadingApiKey = false;
  bool _savingApiKey = false;
  bool _obscureKey = true;
  _AiKeyConfigState _aiKeyState = _AiKeyConfigState.checking;
  String _aiKeyMaskedHint = '';
  String? _aiKeyStatusError;

  // Add Version Form state
  bool _showAddForm = false;
  final _verCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  bool _publishing = false;

  // Download state
  bool _isDownloading = false;
  String _downloadingId = '';
  double _downloadProgress = 0;

  // Device testing overrides
  bool _isUnlimitedAi = false;

  @override
  void initState() {
    super.initState();
    _fetchVersions();
    _isUnlimitedAi = StorageService.isUnlimitedAiMode;
  }

  @override
  void dispose() {
    _apiKeyCtrl.dispose();
    _verCtrl.dispose();
    _descCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  // ── Secret 5-Tap Admin Unlock (Always Centrally Enforced) ─────────────────
  Future<void> _onTitleTap() async {
    if (_verifyingAdminAuth) return;
    final now = DateTime.now();
    if (_lastTapTime == null || now.difference(_lastTapTime!).inSeconds > 2) {
      _tapCount = 1;
    } else {
      _tapCount++;
    }
    _lastTapTime = now;

    if (_tapCount >= 5) {
      _tapCount = 0;
      HapticFeedback.heavyImpact();

      if (_isAdmin) {
        _showSnack('Admin Mode is already active. Use Lock Session to close.');
        return;
      }

      _verifyingAdminAuth = true;
      bool unlocked = false;
      try {
        if (AdminAuthService.isUnlocked) {
          unlocked = true;
        } else {
          unlocked = await showCentralAdminAuthDialog(
            context,
            colors: widget.colors,
          );
        }
      } catch (_) {
        if (mounted) _showSnack('Could not verify central admin session');
        return;
      } finally {
        _verifyingAdminAuth = false;
      }

      if (!unlocked || !mounted) return;

      setState(() => _isAdmin = true);
      _showSnack('Admin mode unlocked');
      _fetchTelemetry();
      _fetchRemoteKey();
    } else if (_tapCount >= 3) {
      HapticFeedback.selectionClick();
    }
  }

  void _relockOnAuthFailure(int statusCode) {
    if (statusCode == 401 || statusCode == 403) {
      AdminAuthService.lock();
      if (mounted) {
        setState(() => _isAdmin = false);
        _showSnack('Admin session expired or rotated. Unlock again.');
      }
    }
  }

  // ── Fetch Telemetry Metrics (Admin Only) ──────────────────────────────────
  Future<void> _fetchTelemetry() async {
    if (!AdminAuthService.isUnlocked) {
      if (mounted) setState(() => _isAdmin = false);
      return;
    }
    setState(() => _loadingMetrics = true);
    TokenMetrics metrics;
    try {
      if (AdminAuthService.hasConfiguredGateway) {
        final result = await AdminAuthService.fetchTelemetryResult();
        if (!mounted) return;
        if (result.authExpired || !AdminAuthService.isUnlocked) {
          _relockOnAuthFailure(401);
          return;
        }
        if (result.reachable) {
          metrics = result.events == null || result.events!.isEmpty
              ? TokenMetrics.empty()
              : TelemetryService.aggregateEvents(result.events!);
        } else {
          metrics = TokenMetrics.unavailable(
            result.error ?? 'Unable to load usage metrics right now.',
          );
        }
      } else {
        metrics = await TelemetryService.fetchTokenMetrics();
      }
    } catch (_) {
      metrics = TokenMetrics.unavailable('Unable to load usage metrics right now.');
    }
    if (mounted) {
      setState(() {
        _metrics = metrics;
        _loadingMetrics = false;
      });
    }
  }

  // ── Fetch Server AI Config Status (Never exposes plaintext key) ───────────
  Future<void> _fetchRemoteKey() async {
    if (!AdminAuthService.isUnlocked) return;
    setState(() {
      _loadingApiKey = true;
      _aiKeyState = _AiKeyConfigState.checking;
      _aiKeyStatusError = null;
    });
    try {
      final cfg = await AdminAuthService.fetchAiConfigStatusResult();
      if (!mounted) return;
      if (cfg.authExpired || !AdminAuthService.isUnlocked) {
        _relockOnAuthFailure(401);
        return;
      }
      setState(() {
        if (!cfg.reachable) {
          _aiKeyState = _AiKeyConfigState.unableToCheck;
          _aiKeyMaskedHint = '';
          _aiKeyStatusError = cfg.error ?? 'Unable to verify server AI key.';
        } else if (cfg.hasApiKey) {
          _aiKeyState = _AiKeyConfigState.configured;
          _aiKeyMaskedHint = cfg.maskedKey;
          _aiKeyStatusError = null;
        } else {
          _aiKeyState = _AiKeyConfigState.notConfigured;
          _aiKeyMaskedHint = '';
          _aiKeyStatusError = null;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _aiKeyState = _AiKeyConfigState.unableToCheck;
          _aiKeyStatusError = 'Unable to check server AI key.';
        });
      }
    } finally {
      if (mounted) setState(() => _loadingApiKey = false);
    }
  }

  // ── Update Server AI Provider Key (Admin Only) ────────────────────────────
  Future<void> _saveRemoteKey() async {
    if (!AdminAuthService.isUnlocked) {
      setState(() => _isAdmin = false);
      _showSnack('Admin authentication required');
      return;
    }
    final key = _apiKeyCtrl.text.trim();
    if (key.isEmpty && _aiKeyState == _AiKeyConfigState.configured) {
      _showSnack('Current server AI key kept unchanged. Paste a new key only to replace it.');
      return;
    }
    if (key.length < 10 || RegExp(r'\s').hasMatch(key)) {
      _showSnack('Please enter a valid API key without spaces');
      return;
    }

    setState(() => _savingApiKey = true);
    try {
      final res = await AdminAuthService.updateAiApiKeyDetailed(key);
      if (!mounted) return;
      if (res.authExpired || !AdminAuthService.isUnlocked) {
        _relockOnAuthFailure(401);
        return;
      }
      if (res.ok) {
        DeepSeekService.setApiKey(key);
        _apiKeyCtrl.clear();
        setState(() {
          _aiKeyState = _AiKeyConfigState.configured;
          _aiKeyMaskedHint = res.maskedKey;
          _aiKeyStatusError = null;
        });
        _showSnack('Server AI key updated and active on this device ✓');
      } else {
        _showSnack(res.error ?? 'Failed to update server AI key');
      }
    } finally {
      if (mounted) setState(() => _savingApiKey = false);
    }
  }

  static bool _isValidHttpUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  // ── Open Link in External Browser ────────────────────────────────────────
  Future<void> _openInBrowser(String url) async {
    final trimmed = VersionManagerScreen.apkUrlForAbi(url.trim(), Abi.current());
    if (!_isValidHttpUrl(trimmed)) {
      _showSnack('Please enter a valid http/https URL');
      return;
    }
    try {
      final uri = Uri.parse(trimmed);
      final launched =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        await launchUrl(uri);
      }
    } catch (e) {
      _showSnack('Could not open in browser: $e');
    }
  }

  static final RegExp _semverRegExp =
      RegExp(r'v?(\d+)\.(\d+)(?:\.(\d+))?(?:\.(\d+))?');

  String get _installedVersion =>
      widget.installedVersionOverride ?? kLunaAppVersion;

  static int? _compareSemverStrings(String a, String b) {
    final matchA = _semverRegExp.firstMatch(a);
    final matchB = _semverRegExp.firstMatch(b);
    if (matchA == null || matchB == null) return null;

    final aMajor = int.parse(matchA.group(1)!);
    final aMinor = int.parse(matchA.group(2)!);
    final aPatch = matchA.group(3) != null ? int.parse(matchA.group(3)!) : 0;
    final aSub = matchA.group(4) != null ? int.parse(matchA.group(4)!) : 0;

    final bMajor = int.parse(matchB.group(1)!);
    final bMinor = int.parse(matchB.group(2)!);
    final bPatch = matchB.group(3) != null ? int.parse(matchB.group(3)!) : 0;
    final bSub = matchB.group(4) != null ? int.parse(matchB.group(4)!) : 0;

    if (aMajor != bMajor) return aMajor.compareTo(bMajor);
    if (aMinor != bMinor) return aMinor.compareTo(bMinor);
    if (aPatch != bPatch) return aPatch.compareTo(bPatch);
    return aSub.compareTo(bSub);
  }

  static void _sortVersionsDescending(List<_VersionEntry> list) {
    list.sort((a, b) {
      final cmp = _compareSemverStrings(b.version, a.version);
      if (cmp != null && cmp != 0) return cmp;
      final dtA = DateTime.tryParse(a.date)?.toUtc();
      final dtB = DateTime.tryParse(b.date)?.toUtc();
      if (dtA != null && dtB != null) return dtB.compareTo(dtA);
      return b.date.compareTo(a.date);
    });
  }

  // ── Fetch public releases (Open without admin credentials) ───────────────
  Future<void> _fetchVersions() async {
    setState(() {
      _loading = true;
      _timedOut = false;
      _error = null;
    });
    try {
      if (AdminAuthService.hasConfiguredGateway) {
        try {
          final gatewayList = await AdminAuthService.fetchPublicVersions();
          if (!mounted) return;
          if (gatewayList != null) {
            final parsed = gatewayList
                .map((v) => _VersionEntry(
                      id: v['id']?.toString() ?? '',
                      version: v['version']?.toString().trim() ?? '',
                      description: v['notes']?.toString() ??
                          v['description']?.toString() ??
                          '',
                      url: v['url']?.toString().trim() ?? '',
                      date: v['createdAt']?.toString() ??
                          v['date']?.toString() ??
                          '',
                    ))
                .where((e) => e.version.isNotEmpty || e.url.isNotEmpty)
                .toList();
            _sortVersionsDescending(parsed);
            setState(() {
              _versions = parsed;
              _loading = false;
            });
            return;
          }
        } catch (_) {
          // Seamlessly fall back to Firebase RTDB read for public updates.
        }
      }
      final getFn = VersionManagerScreen.rtdbClientOverride?.get ?? http.get;
      final res = await getFn(Uri.parse('$_dbBase.json'))
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;

      if (res.statusCode == 200) {
        final body = json.decode(res.body);
        if (body == null) {
          setState(() {
            _versions = [];
            _loading = false;
          });
          return;
        }
        final list = <_VersionEntry>[];
        void collectEntry(String id, dynamic rawValue) {
          if (rawValue is! Map) return;
          final v = Map<String, dynamic>.from(rawValue);
          final version = v['version']?.toString().trim() ?? '';
          final url = v['url']?.toString().trim() ?? '';
          if (version.isEmpty && url.isEmpty) return;
          list.add(_VersionEntry(
            id: id,
            version: version,
            description: v['description']?.toString() ?? '',
            url: url,
            date: v['date']?.toString() ?? '',
          ));
        }

        if (body is Map) {
          body.forEach((key, value) => collectEntry(key.toString(), value));
        } else if (body is List) {
          for (var i = 0; i < body.length; i++) {
            collectEntry(i.toString(), body[i]);
          }
        } else {
          setState(() {
            _error = 'Unexpected server response format';
            _loading = false;
          });
          return;
        }

        // Sort semantically (e.g., v1.2 > v1.1.24.5 > v1.1.24)
        _sortVersionsDescending(list);

        setState(() {
          _versions = list;
          _loading = false;
        });
      } else {
        setState(() {
          _error = 'Server error ${res.statusCode}';
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      final isTimeout = e.toString().contains('TimeoutException') ||
          e.toString().contains('SocketException');
      setState(() {
        _timedOut = isTimeout;
        _error = isTimeout ? null : e.toString().split('\n').first;
        _loading = false;
      });
    }
  }

  // ── Publish new version (Backend Admin Session Required) ──────────────────
  Future<void> _publishVersion() async {
    if (!AdminAuthService.isUnlocked) {
      setState(() => _isAdmin = false);
      _showSnack('Admin authentication required');
      return;
    }
    final ver = _verCtrl.text.trim();
    final desc = _descCtrl.text.trim();
    final url = _urlCtrl.text.trim();

    if (ver.isEmpty || url.isEmpty) {
      _showSnack('Version and download URL are required');
      return;
    }
    if (!_isValidHttpUrl(url)) {
      _showSnack('Download URL must be a valid http/https URL');
      return;
    }

    setState(() => _publishing = true);
    try {
      final id = 'v_${DateTime.now().toUtc().millisecondsSinceEpoch}';
      final res = await AdminAuthService.publishVersion(
        id: id,
        version: ver,
        notes: desc,
        url: url,
      );

      if (!mounted) return;
      if (res.statusCode == 200 || res.statusCode == 201) {
        _verCtrl.clear();
        _descCtrl.clear();
        _urlCtrl.clear();
        setState(() => _showAddForm = false);
        _showSnack('$ver published successfully! 🎉');
        await _fetchVersions();
      } else {
        _relockOnAuthFailure(res.statusCode);
        _showSnack('Failed to publish: HTTP ${res.statusCode}');
      }
    } catch (e) {
      _showSnack('Publish error: ${e.toString().split('\n').first}');
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  // ── Edit version (Backend Admin Session Required) ─────────────────────────
  Future<void> _editVersion(
      _VersionEntry entry, String newVer, String newDesc, String newUrl) async {
    if (!AdminAuthService.isUnlocked) {
      setState(() => _isAdmin = false);
      _showSnack('Admin authentication required');
      return;
    }
    final ver = newVer.trim();
    final url = newUrl.trim();
    if (ver.isEmpty || url.isEmpty) {
      _showSnack('Version and download URL are required');
      return;
    }
    if (!_isValidHttpUrl(url)) {
      _showSnack('Download URL must be a valid http/https URL');
      return;
    }
    try {
      final res = await AdminAuthService.editVersion(
        id: entry.id,
        version: ver,
        notes: newDesc.trim(),
        url: url,
      );

      if (!mounted) return;
      if (res.statusCode == 200) {
        _showSnack('Version updated ✓');
        await _fetchVersions();
      } else {
        _relockOnAuthFailure(res.statusCode);
        _showSnack('Failed to update: ${res.statusCode}');
      }
    } catch (e) {
      _showSnack('Error updating: $e');
    }
  }

  // ── Delete version (Backend Admin Session Required) ───────────────────────
  Future<void> _deleteVersion(_VersionEntry entry) async {
    if (!AdminAuthService.isUnlocked) {
      setState(() => _isAdmin = false);
      _showSnack('Admin authentication required');
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
          side: BorderSide(
            color: widget.colors.onSurface.withValues(alpha: 0.1),
          ),
        ),
        title: Text(
          'Delete ${entry.version}?',
          style: LunaTypography.cardTitle(widget.colors.onSurface, fontSize: 21),
        ),
        content: Text(
          'This will remove it from Firebase permanently.',
          style: LunaTypography.body(
            widget.colors.onSurface.withValues(alpha: 0.68),
            fontSize: 13,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              'Cancel',
              style: LunaTypography.label(
                widget.colors.onSurface.withValues(alpha: 0.64),
                fontSize: 13,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              'Delete',
              style: LunaTypography.label(
                const Color(0xFFE07D7D),
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final res = await AdminAuthService.deleteVersion(entry.id);
      if (!mounted) return;
      if (res.statusCode == 200) {
        _showSnack('${entry.version} deleted');
        await _fetchVersions();
      } else {
        _relockOnAuthFailure(res.statusCode);
        _showSnack('Failed to delete: ${res.statusCode}');
      }
    } catch (e) {
      _showSnack('Delete error: $e');
    }
  }

  // ── Download + install APK ────────────────────────────────────────────────
  Future<void> _downloadAndInstall(_VersionEntry ver) async {
    if (_isDownloading) return;
    final trimmedUrl =
        VersionManagerScreen.apkUrlForAbi(ver.url.trim(), Abi.current());
    if (!_isValidHttpUrl(trimmedUrl)) {
      _showSnack('Invalid APK download URL');
      return;
    }

    if (Platform.isAndroid) {
      final status = await Permission.requestInstallPackages.request();
      if (!status.isGranted) {
        _showSnack('Enable "Install unknown apps" in settings first');
        return;
      }
    }

    if (!mounted) return;
    setState(() {
      _isDownloading = true;
      _downloadingId = ver.id;
      _downloadProgress = 0;
    });

    File? file;
    http.Client? client;
    try {
      final dir = await getTemporaryDirectory();
      final safeName =
          'Luna_${ver.version.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}.apk';
      file = File('${dir.path}/$safeName');
      client = http.Client();
      final request = http.Request('GET', Uri.parse(trimmedUrl));
      final response =
          await client.send(request).timeout(const Duration(seconds: 20));

      if (response.statusCode != 200) {
        throw Exception(
            'Download returned HTTP ${response.statusCode}. The release asset may still be building or unavailable.');
      }

      final total = response.contentLength ?? 0;
      int received = 0;

      final sink = file.openWrite();
      try {
        await for (final chunk
            in response.stream.timeout(const Duration(seconds: 30))) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0 && mounted) {
            setState(() => _downloadProgress = received / total);
          }
        }
      } finally {
        await sink.close();
      }

      final fileSize = await file.length();
      if (fileSize < 500000) {
        throw Exception(
            'Downloaded file is incomplete ($fileSize bytes). Please try again.');
      }

      // Every Android APK is a ZIP container beginning with 'PK\x03\x04'.
      final header = await file.openRead(0, 4).fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
      if (header.length < 4 ||
          header[0] != 0x50 ||
          header[1] != 0x4B ||
          header[2] != 0x03 ||
          header[3] != 0x04) {
        throw Exception(
            'Downloaded file is not a valid Android APK package. Use Browser download instead.');
      }

      if (mounted) {
        setState(() {
          _isDownloading = false;
          _downloadingId = '';
          _downloadProgress = 0;
        });
        final openResult = await OpenFilex.open(file.path,
            type: 'application/vnd.android.package-archive');
        if (openResult.type != ResultType.done) {
          _showSnack(
              'Could not launch installer (${openResult.message}). Try Browser download.');
        }
      }
    } catch (e) {
      if (file != null) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _downloadingId = '';
          _downloadProgress = 0;
        });
        _showSnack('Download failed: ${e.toString().split('\n').first}');
      }
    } finally {
      client?.close();
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    final c = widget.colors;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          msg,
          style: LunaTypography.body(
            c.onSurface,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.onSurface.withValues(alpha: 0.12)),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const adminGold = Color(0xFFD6B46A);
    final c = widget.colors;
    final gutter = LunaTokens.pageGutter(context);
    final compact = LunaTokens.isCompactWidth(context);

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────────────────
            Padding(
              padding: EdgeInsets.fromLTRB(compact ? 4 : 8, 10, compact ? 4 : 8, 6),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 18,
                      color: c.onSurface.withValues(alpha: 0.65),
                    ),
                    onPressed: widget.onClose,
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _onTitleTap,
                      child: Column(
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  'Luna Updates',
                                  overflow: TextOverflow.ellipsis,
                                  style: LunaTypography.cardTitle(
                                    c.onSurface,
                                    fontSize: compact ? 21 : 23,
                                  ),
                                ),
                              ),
                              if (_isAdmin) ...[
                                const SizedBox(width: 7),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: adminGold.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(
                                      LunaTokens.radiusPill,
                                    ),
                                    border: Border.all(
                                      color: adminGold.withValues(alpha: 0.4),
                                    ),
                                  ),
                                  child: Text(
                                    'ADMIN',
                                    style: LunaTypography.eyebrow(
                                      adminGold,
                                      fontSize: 9,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 1),
                          Text(
                            _isAdmin
                                ? 'Admin console active · $_installedVersion'
                                : 'Installed $_installedVersion · Select a release',
                            style: LunaTypography.label(
                              _isAdmin
                                  ? adminGold.withValues(alpha: 0.82)
                                  : c.onSurface.withValues(alpha: 0.48),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh releases',
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 20,
                      color: c.onSurface.withValues(alpha: 0.6),
                    ),
                    onPressed: () {
                      _fetchVersions();
                      if (_isAdmin) {
                        _fetchTelemetry();
                        _fetchRemoteKey();
                      }
                    },
                  ),
                ],
              ),
            ),

            // ── Download progress banner ──────────────────────────────────
            if (_isDownloading)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: c.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(16),
                    border:
                        Border.all(color: c.primary.withValues(alpha: 0.25)),
                  ),
                  child: Column(children: [
                    Row(children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            value:
                                _downloadProgress > 0 ? _downloadProgress : null,
                            strokeWidth: 2,
                            color: c.accent),
                      ),
                      const SizedBox(width: 12),
                      Text(
                          _downloadProgress > 0
                              ? 'Downloading ${(_downloadProgress * 100).toStringAsFixed(0)}% · hang tight'
                              : 'Downloading...',
                          style: GoogleFonts.dmSans(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: c.onSurface)),
                    ]),
                    if (_downloadProgress > 0) ...[
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _downloadProgress,
                          backgroundColor: c.onSurface.withValues(alpha: 0.1),
                          valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                          minHeight: 3,
                        ),
                      ),
                    ],
                  ]),
                ),
              ),

            // ── Main Content Area ─────────────────────────────────────────
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  gutter,
                  14,
                  gutter,
                  MediaQuery.paddingOf(context).bottom + 36,
                ),
                children: [
                  // ── ADMIN SECTION ─────────────────────────────────────────
                  if (_isAdmin) ...[
                    // 1. AI Token Consumption Telemetry
                    _AdminTelemetryCard(
                      metrics: _metrics,
                      loading: _loadingMetrics,
                      colors: c,
                      onRefresh: _fetchTelemetry,
                    ),
                    const SizedBox(height: 16),

                    // 2. Active Remote API Key Management
                    _AdminApiKeyCard(
                      ctrl: _apiKeyCtrl,
                      loadingStatus: _loadingApiKey,
                      saving: _savingApiKey,
                      keyState: _aiKeyState,
                      maskedHint: _aiKeyMaskedHint,
                      statusError: _aiKeyStatusError,
                      obscure: _obscureKey,
                      colors: c,
                      onToggleObscure: () =>
                          setState(() => _obscureKey = !_obscureKey),
                      onRefreshStatus: _fetchRemoteKey,
                      onSave: _saveRemoteKey,
                    ),
                    const SizedBox(height: 16),

                    // 3. Testing Overrides (Unlimited AI Mode)
                    _AdminTestingOverridesCard(
                      isUnlimited: _isUnlimitedAi,
                      colors: c,
                      onToggleUnlimited: (val) async {
                        await StorageService.setUnlimitedAiMode(val);
                        setState(() => _isUnlimitedAi = val);
                        _showSnack(val
                            ? 'Unlimited AI mode active on this device ✓'
                            : 'Standard daily AI limit restored');
                      },
                    ),
                    const SizedBox(height: 16),

                    // 3b. Centrally Enforced Cross-Device Admin Access
                    AdminAuthManagementCard(
                      colors: c,
                      onFeedback: _showSnack,
                      onLocked: () {
                        if (mounted) setState(() => _isAdmin = false);
                      },
                    ),
                    const SizedBox(height: 16),

                    // 4. Add Version Trigger
                    GestureDetector(
                      onTap: () => setState(() => _showAddForm = !_showAddForm),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: c.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: c.primary.withValues(alpha: 0.35)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                                _showAddForm
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.add_rounded,
                                size: 18,
                                color: c.accent),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                _showAddForm
                                    ? 'Close Add Build Form'
                                    : '+ Add New Release Build',
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: c.accent),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    if (_showAddForm) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: c.surface.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                              color: c.onSurface.withValues(alpha: 0.08)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Publish New Release',
                                style: GoogleFonts.cormorantGaramond(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                    color: c.onSurface)),
                            const SizedBox(height: 12),
                            _AdminField(
                                ctrl: _verCtrl,
                                hint: 'Version tag (e.g. v1.0.1)',
                                colors: c),
                            const SizedBox(height: 8),
                            _AdminField(
                                ctrl: _descCtrl,
                                hint: 'Release highlights / changelog',
                                colors: c,
                                maxLines: 2),
                            const SizedBox(height: 8),
                            _AdminField(
                                ctrl: _urlCtrl,
                                hint: 'Direct APK download URL',
                                colors: c),
                            const SizedBox(height: 14),
                            GestureDetector(
                              onTap: _publishing ? null : _publishVersion,
                              child: Container(
                                width: double.infinity,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                      colors: [c.primary, c.secondary]),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Center(
                                  child: _publishing
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white))
                                      : Text('Publish Version to Firebase',
                                          style: LunaTypography.label(
                                              Colors.white,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w700)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: Text('DISTRIBUTED BUILDS',
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: c.onSurface.withValues(alpha: 0.35),
                                  letterSpacing: 1.2)),
                        ),
                        const SizedBox(width: 8),
                        Text('${_versions.length} versions',
                            style: GoogleFonts.dmSans(
                                fontSize: 11,
                                color: c.onSurface.withValues(alpha: 0.35))),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],

                  // ── VERSIONS LIST ──────────────────────────────────────────
                  if (_loading)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 40),
                        child: Column(children: [
                          SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: c.accent)),
                          const SizedBox(height: 14),
                          Text('Checking for updates...',
                              style: GoogleFonts.dmSans(
                                  fontSize: 12,
                                  color:
                                      c.onSurface.withValues(alpha: 0.35))),
                        ]),
                      ),
                    )
                  else if (_timedOut)
                    _EmptyState(
                        icon: Icons.wifi_off_rounded,
                        title: 'No internet connection',
                        subtitle:
                            'Connect to Wi-Fi or mobile data to check for updates.',
                        colors: c,
                        onRetry: _fetchVersions)
                  else if (_error != null)
                    _EmptyState(
                        icon: Icons.error_outline_rounded,
                        title: 'Could not load updates',
                        subtitle: _error!,
                        colors: c,
                        onRetry: _fetchVersions)
                  else if (_versions.isEmpty)
                    _EmptyState(
                        icon: Icons.verified_outlined,
                        title: 'No updates listed yet',
                        subtitle: 'You are on the latest release.',
                        colors: c)
                  else
                    ..._versions.asMap().entries.map((entry) {
                      final i = entry.key;
                      final ver = entry.value;
                      final cmp = _compareSemverStrings(ver.version, _installedVersion);
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _VersionCard(
                          key: ValueKey(ver.id),
                          ver: ver,
                          colors: c,
                          isAdmin: _isAdmin,
                          isDownloading:
                              _isDownloading && _downloadingId == ver.id,
                          anyDownloading: _isDownloading,
                          downloadProgress: _downloadingId == ver.id
                              ? _downloadProgress
                              : 0,
                          isLatest: i == 0,
                          isInstalledVersion: cmp == 0,
                          isUpdateAvailable: cmp != null && cmp > 0,
                          onInstall: () => _downloadAndInstall(ver),
                          onOpenBrowser: () => _openInBrowser(ver.url),
                          onEdit: (v, d, u) => _editVersion(ver, v, d, u),
                          onDelete: () => _deleteVersion(ver),
                        ),
                      );
                    }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Admin Telemetry Card ──────────────────────────────────────────────────────
class _AdminTelemetryCard extends StatelessWidget {
  final TokenMetrics metrics;
  final bool loading;
  final PhaseColors colors;
  final VoidCallback onRefresh;

  const _AdminTelemetryCard({
    required this.metrics,
    required this.loading,
    required this.colors,
    required this.onRefresh,
  });

  String _formatNum(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(2)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return n.toString();
  }

  @override
  Widget build(BuildContext context) {
    final c = colors;
    const adminGold = Color(0xFFD6B46A);
    final stacked = LunaTokens.isCompactWidth(context) ||
        LunaTokens.isLargeText(context);

    return Container(
      padding: EdgeInsets.all(LunaTokens.cardPadding(context)),
      decoration: LunaTokens.cardSurface(
        c,
        borderColor: adminGold.withValues(alpha: 0.3),
        radius: LunaTokens.radiusCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: adminGold.withValues(alpha: 0.14),
                ),
                child: const Icon(Icons.bolt_rounded, size: 17, color: adminGold),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'AI Usage & Token Consumption',
                  style: LunaTypography.cardTitle(c.onSurface, fontSize: 19),
                ),
              ),
              const SizedBox(width: 8),
              if (loading)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: adminGold,
                  ),
                )
              else
                IconButton(
                  tooltip: 'Refresh usage telemetry',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  onPressed: onRefresh,
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 17,
                    color: adminGold.withValues(alpha: 0.85),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Aggregated telemetry reported from all installed devices',
            style: LunaTypography.body(
              c.onSurface.withValues(alpha: 0.56),
              fontSize: 12,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 14),

          if (!metrics.isAvailable)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFD94F6E).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: const Color(0xFFD94F6E).withValues(alpha: 0.28),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.cloud_off_rounded,
                    size: 17,
                    color: Color(0xFFFF9DB2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      metrics.unavailableReason ??
                          'Usage telemetry is currently unavailable.',
                      style: LunaTypography.body(
                        const Color(0xFFFFC1CE),
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: loading ? null : onRefresh,
                    child: Text(
                      'Retry',
                      style: LunaTypography.label(adminGold, fontSize: 12),
                    ),
                  ),
                ],
              ),
            )
          else if (stacked)
            Column(
              children: [
                _MetricRowTile(
                  title: 'TODAY',
                  value: _formatNum(metrics.todayTokens),
                  subtitle: '${metrics.todayRequests} requests',
                  accentColor: adminGold,
                  colors: c,
                ),
                const SizedBox(height: 8),
                _MetricRowTile(
                  title: 'THIS WEEK',
                  value: _formatNum(metrics.weekTokens),
                  subtitle: 'past 7 days · ${metrics.weekRequests} req',
                  accentColor: c.accent,
                  colors: c,
                ),
                const SizedBox(height: 8),
                _MetricRowTile(
                  title: 'ALL-TIME',
                  value: _formatNum(metrics.totalTokens),
                  subtitle:
                      '~\$${metrics.estimatedCostUsd.toStringAsFixed(3)} · ${metrics.totalRequests} req',
                  accentColor: const Color(0xFF6BBF9B),
                  colors: c,
                ),
              ],
            )
          else
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _MetricTile(
                      title: 'TODAY',
                      value: _formatNum(metrics.todayTokens),
                      subtitle: '${metrics.todayRequests} requests',
                      accentColor: adminGold,
                      colors: c,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _MetricTile(
                      title: 'THIS WEEK',
                      value: _formatNum(metrics.weekTokens),
                      subtitle: '7d · ${metrics.weekRequests} req',
                      accentColor: c.accent,
                      colors: c,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _MetricTile(
                      title: 'ALL-TIME',
                      value: _formatNum(metrics.totalTokens),
                      subtitle:
                          '~\$${metrics.estimatedCostUsd.toStringAsFixed(3)} · ${metrics.totalRequests} req',
                      accentColor: const Color(0xFF6BBF9B),
                      colors: c,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MetricRowTile extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final Color accentColor;
  final PhaseColors colors;

  const _MetricRowTile({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.accentColor,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: LunaTypography.eyebrow(accentColor, fontSize: 9.5),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.55),
                    fontSize: 11.5,
                  ).copyWith(fontFeatures: LunaTypography.liningDigits),
                ),
              ],
            ),
          ),
          Flexible(
            flex: 2,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                value,
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 19)
                    .copyWith(fontFeatures: LunaTypography.liningDigits),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final Color accentColor;
  final PhaseColors colors;

  const _MetricTile({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.accentColor,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: GoogleFonts.dmSans(
              fontSize: 9,
              fontWeight: FontWeight.w800,
              color: accentColor,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: GoogleFonts.dmSans(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: colors.onSurface,
            ),
          ),
          Text(
            subtitle,
            style: GoogleFonts.dmSans(
              fontSize: 10,
              color: colors.onSurface.withValues(alpha: 0.4),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Admin API Key Card ────────────────────────────────────────────────────────
class _AdminApiKeyCard extends StatelessWidget {
  final TextEditingController ctrl;
  final bool loadingStatus;
  final bool saving;
  final _AiKeyConfigState keyState;
  final String maskedHint;
  final String? statusError;
  final bool obscure;
  final PhaseColors colors;
  final VoidCallback onToggleObscure;
  final VoidCallback onRefreshStatus;
  final VoidCallback onSave;

  const _AdminApiKeyCard({
    required this.ctrl,
    required this.loadingStatus,
    required this.saving,
    required this.keyState,
    required this.maskedHint,
    this.statusError,
    required this.obscure,
    required this.colors,
    required this.onToggleObscure,
    required this.onRefreshStatus,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final (statusLabel, statusDetail, statusColor, statusIcon) = switch (keyState) {
      _AiKeyConfigState.checking => (
          'Checking...',
          'Verifying server key state',
          c.accent,
          Icons.sync_rounded,
        ),
      _AiKeyConfigState.configured => (
          'Configured',
          maskedHint.isNotEmpty
              ? 'Active key on server: $maskedHint'
              : 'Active key is configured on server (hidden for security)',
          const Color(0xFF4CAF88),
          Icons.check_circle_outline_rounded,
        ),
      _AiKeyConfigState.notConfigured => (
          'Not configured',
          'No DeepSeek API key is saved on the server yet.',
          const Color(0xFFF2B43A),
          Icons.warning_amber_rounded,
        ),
      _AiKeyConfigState.unableToCheck => (
          'Unable to check',
          statusError ?? 'Could not reach server to check AI configuration.',
          const Color(0xFFD94F6E),
          Icons.cloud_off_rounded,
        ),
    };

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.primary.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.primary.withValues(alpha: 0.14),
                ),
                child: Icon(Icons.vpn_key_outlined, size: 16, color: c.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Active DeepSeek API Key',
                  style: LunaTypography.cardTitle(c.onSurface, fontSize: 19),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                  border: Border.all(color: statusColor.withValues(alpha: 0.32)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(statusIcon, size: 12, color: statusColor),
                    const SizedBox(width: 5),
                    Text(
                      statusLabel,
                      style: LunaTypography.label(
                        statusColor,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  statusDetail,
                  style: GoogleFonts.dmSans(
                    fontSize: 11.5,
                    color: c.onSurface.withValues(alpha: 0.64),
                  ),
                ),
              ),
              if (keyState == _AiKeyConfigState.unableToCheck)
                TextButton(
                  onPressed: loadingStatus ? null : onRefreshStatus,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(
                    'Retry',
                    style: LunaTypography.label(c.accent, fontSize: 11.5),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            obscureText: obscure,
            style: GoogleFonts.dmSans(fontSize: 13, color: c.onSurface),
            decoration: InputDecoration(
              filled: true,
              fillColor: c.background.withValues(alpha: 0.6),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: c.accent, width: 1.5)),
              hintText: keyState == _AiKeyConfigState.configured
                  ? 'Replace active key (leave blank to keep current)'
                  : 'Enter DeepSeek API key',
              hintStyle: TextStyle(
                  fontSize: 12, color: c.onSurface.withValues(alpha: 0.38)),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              suffixIcon: IconButton(
                icon: Icon(
                  obscure ? Icons.visibility_off : Icons.visibility,
                  size: 16,
                  color: c.onSurface.withValues(alpha: 0.4),
                ),
                onPressed: onToggleObscure,
              ),
            ),
          ),
          const SizedBox(height: 10),
          GestureDetector(
            onTap: saving ? null : onSave,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: c.primary.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.primary.withValues(alpha: 0.4)),
              ),
              child: Center(
                child: saving
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text(
                        keyState == _AiKeyConfigState.configured
                            ? 'Replace Server Key'
                            : 'Save Key to Server',
                        style: LunaTypography.label(
                            c.accent,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Admin Testing Overrides Card ──────────────────────────────────────────────
class _AdminTestingOverridesCard extends StatelessWidget {
  final bool isUnlimited;
  final PhaseColors colors;
  final ValueChanged<bool> onToggleUnlimited;

  const _AdminTestingOverridesCard({
    required this.isUnlimited,
    required this.colors,
    required this.onToggleUnlimited,
  });

  @override
  Widget build(BuildContext context) {
    final c = colors;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isUnlimited
              ? Colors.amber.withValues(alpha: 0.5)
              : c.primary.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: (isUnlimited ? const Color(0xFFD6B46A) : c.primary)
                      .withValues(alpha: 0.14),
                ),
                child: Icon(
                  Icons.science_outlined,
                  size: 16,
                  color: isUnlimited ? const Color(0xFFD6B46A) : c.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Device Testing Controls',
                  style: LunaTypography.cardTitle(c.onSurface, fontSize: 19),
                ),
              ),
              if (isUnlimited) ...[
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFD6B46A).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                    border: Border.all(
                      color: const Color(0xFFD6B46A).withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    'UNLIMITED',
                    style: LunaTypography.eyebrow(
                      const Color(0xFFD6B46A),
                      fontSize: 9,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Overrides daily request caps on this device while maintaining complete token telemetry tracking',
            style: GoogleFonts.dmSans(
              fontSize: 11,
              color: c.onSurface.withValues(alpha: 0.45),
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: c.background.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isUnlimited
                    ? Colors.amber.withValues(alpha: 0.3)
                    : c.onSurface.withValues(alpha: 0.08),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Unlimited AI Tokens / Requests',
                        style: GoogleFonts.dmSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isUnlimited
                            ? 'Active: Zero rate-limiting, all requests processed'
                            : 'Standard: Capped at ${StorageService.maxDailyAiRequests} requests/day',
                        style: GoogleFonts.dmSans(
                          fontSize: 11,
                          color: isUnlimited
                              ? Colors.amber.withValues(alpha: 0.8)
                              : c.onSurface.withValues(alpha: 0.4),
                        ),
                      ),
                    ],
                  ),
                ),
                Switch.adaptive(
                  value: isUnlimited,
                  activeThumbColor: Colors.amber,
                  activeTrackColor: Colors.amber.withValues(alpha: 0.3),
                  onChanged: onToggleUnlimited,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Version Card (with Admin Edit/Delete support) ─────────────────────────────
class _VersionCard extends StatefulWidget {
  final _VersionEntry ver;
  final PhaseColors colors;
  final bool isAdmin;
  final bool isDownloading;
  final bool anyDownloading;
  final double downloadProgress;
  final bool isLatest;
  final bool isInstalledVersion;
  final bool isUpdateAvailable;
  final VoidCallback onInstall;
  final VoidCallback onOpenBrowser;
  final Function(String ver, String desc, String url) onEdit;
  final VoidCallback onDelete;

  const _VersionCard({
    super.key,
    required this.ver,
    required this.colors,
    required this.isAdmin,
    required this.isDownloading,
    this.anyDownloading = false,
    required this.downloadProgress,
    required this.isLatest,
    this.isInstalledVersion = false,
    this.isUpdateAvailable = false,
    required this.onInstall,
    required this.onOpenBrowser,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  State<_VersionCard> createState() => _VersionCardState();
}

class _VersionCardState extends State<_VersionCard> {
  bool _editing = false;
  late TextEditingController _editVer;
  late TextEditingController _editDesc;
  late TextEditingController _editUrl;

  @override
  void initState() {
    super.initState();
    _editVer = TextEditingController(text: widget.ver.version);
    _editDesc = TextEditingController(text: widget.ver.description);
    _editUrl = TextEditingController(text: widget.ver.url);
  }

  @override
  void didUpdateWidget(covariant _VersionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ver.id != widget.ver.id ||
        (!_editing &&
            (oldWidget.ver.version != widget.ver.version ||
                oldWidget.ver.description != widget.ver.description ||
                oldWidget.ver.url != widget.ver.url))) {
      _editVer.text = widget.ver.version;
      _editDesc.text = widget.ver.description;
      _editUrl.text = widget.ver.url;
      if (oldWidget.ver.id != widget.ver.id) {
        _editing = false;
      }
    }
  }

  @override
  void dispose() {
    _editVer.dispose();
    _editDesc.dispose();
    _editUrl.dispose();
    super.dispose();
  }

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];

  String _formatDate(String iso) {
    if (iso.isEmpty) return '';
    try {
      final d = DateTime.parse(iso);
      return '${d.day} ${_months[d.month - 1]} ${d.year}';
    } catch (_) {
      return iso;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final dateStr = _formatDate(widget.ver.date);
    final stackActions = MediaQuery.sizeOf(context).width < 340 ||
        LunaTokens.isLargeText(context);

    return Container(
      padding: EdgeInsets.all(LunaTokens.cardPadding(context)),
      decoration: LunaTokens.cardSurface(
        c,
        elevated: widget.isLatest,
        borderColor: widget.isLatest
            ? c.primary.withValues(alpha: 0.35)
            : c.onSurface.withValues(alpha: 0.08),
        radius: LunaTokens.radiusCard,
      ),
      child: _editing
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                    child: Text('Edit ${widget.ver.version}',
                        overflow: TextOverflow.ellipsis,
                        style: LunaTypography.body(
                          c.onSurface,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        )),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 17),
                    onPressed: () => setState(() => _editing = false),
                  ),
                ]),
                const SizedBox(height: 8),
                _AdminField(ctrl: _editVer, hint: 'Version tag', colors: c),
                const SizedBox(height: 6),
                _AdminField(
                    ctrl: _editDesc,
                    hint: 'Description',
                    colors: c,
                    maxLines: 2),
                const SizedBox(height: 6),
                _AdminField(
                    ctrl: _editUrl, hint: 'Download APK URL', colors: c),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () {
                          widget.onEdit(
                            _editVer.text.trim(),
                            _editDesc.text.trim(),
                            _editUrl.text.trim(),
                          );
                          setState(() => _editing = false);
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: c.primary,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          'Save Changes',
                          style: LunaTypography.label(
                            Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          if (widget.isLatest)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                  color: c.primary.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(
                                      LunaTokens.radiusPill)),
                              child: Text('LATEST',
                                  style: LunaTypography.eyebrow(
                                    c.accent,
                                    fontSize: 9.5,
                                    letterSpacing: 1,
                                  )),
                            ),
                          if (widget.isInstalledVersion)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                  color: c.onSurface.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(
                                      LunaTokens.radiusPill)),
                              child: Text('INSTALLED',
                                  style: LunaTypography.eyebrow(
                                    c.onSurface.withValues(alpha: 0.78),
                                    fontSize: 9.5,
                                    letterSpacing: 1,
                                  )),
                            )
                          else if (widget.isUpdateAvailable)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                  color: const Color(0xFF43B97F).withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(
                                      LunaTokens.radiusPill)),
                              child: Text('UPDATE AVAILABLE',
                                  style: LunaTypography.eyebrow(
                                    const Color(0xFF7BE3B0),
                                    fontSize: 9.5,
                                    letterSpacing: 0.8,
                                  )),
                            ),
                          Text(
                            widget.ver.version,
                            style: LunaTypography.body(
                              c.onSurface,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ).copyWith(fontFeatures: LunaTypography.liningDigits),
                          ),
                          if (dateStr.isNotEmpty)
                            Text(
                              dateStr,
                              style: LunaTypography.label(
                                c.onSurface.withValues(alpha: 0.54),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ).copyWith(
                                  fontFeatures: LunaTypography.liningDigits),
                            ),
                        ],
                      ),
                    ),
                    if (widget.isAdmin) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Edit build',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        onPressed: () => setState(() => _editing = true),
                        icon: Icon(
                          Icons.edit_outlined,
                          size: 17,
                          color: c.accent.withValues(alpha: 0.8),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Delete build',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        onPressed: widget.onDelete,
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 17,
                          color: Color(0xFFE07D7D),
                        ),
                      ),
                    ],
                  ],
                ),

                if (widget.ver.description.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    widget.ver.description,
                    style: LunaTypography.body(
                      c.onSurface.withValues(alpha: 0.72),
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                ],

                const SizedBox(height: 14),

                if (stackActions)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildInstallButton(c),
                      const SizedBox(height: 8),
                      _buildBrowserButton(c),
                    ],
                  )
                else
                  Row(
                    children: [
                      Expanded(flex: 3, child: _buildInstallButton(c)),
                      const SizedBox(width: 8),
                      Expanded(flex: 2, child: _buildBrowserButton(c)),
                    ],
                  ),
              ],
            ),
    );
  }

  Widget _buildInstallButton(PhaseColors c) {
    final disabledAsInstalled = widget.isInstalledVersion && !widget.isDownloading;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: (widget.anyDownloading || disabledAsInstalled)
            ? null
            : widget.onInstall,
        borderRadius: BorderRadius.circular(14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          decoration: BoxDecoration(
            gradient: (widget.isDownloading || disabledAsInstalled)
                ? null
                : LinearGradient(colors: [
                    c.primary,
                    c.secondary.withValues(alpha: 0.9),
                  ]),
            color: widget.isDownloading
                ? c.primary.withValues(alpha: 0.1)
                : (disabledAsInstalled
                    ? c.onSurface.withValues(alpha: 0.08)
                    : null),
            borderRadius: BorderRadius.circular(14),
            border: widget.isDownloading
                ? Border.all(color: c.primary.withValues(alpha: 0.25))
                : (disabledAsInstalled
                    ? Border.all(color: c.onSurface.withValues(alpha: 0.14))
                    : null),
          ),
          child: Center(
            child: widget.isDownloading
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: c.accent,
                          value: widget.downloadProgress > 0
                              ? widget.downloadProgress
                              : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          widget.downloadProgress > 0
                              ? 'Downloading ${(widget.downloadProgress * 100).toStringAsFixed(0)}%'
                              : 'Starting...',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: LunaTypography.label(
                            c.accent,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        disabledAsInstalled
                            ? Icons.check_circle_outline_rounded
                            : Icons.download_rounded,
                        size: 16,
                        color: disabledAsInstalled
                            ? c.onSurface.withValues(alpha: 0.72)
                            : Colors.white,
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          disabledAsInstalled ? 'Installed' : 'Install APK',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: LunaTypography.label(
                            disabledAsInstalled
                                ? c.onSurface.withValues(alpha: 0.72)
                                : Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildBrowserButton(PhaseColors c) {
    return Material(
      color: c.background.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: widget.onOpenBrowser,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.onSurface.withValues(alpha: 0.14)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.open_in_new_rounded, size: 15, color: c.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Browser',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: LunaTypography.label(
                    c.onSurface,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Admin text field ──────────────────────────────────────────────────────────
class _AdminField extends StatelessWidget {
  final TextEditingController ctrl;
  final String hint;
  final PhaseColors colors;
  final int maxLines;

  const _AdminField({
    required this.ctrl,
    required this.hint,
    required this.colors,
    this.maxLines = 1,
  });

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: ctrl,
      maxLines: maxLines,
      style: LunaTypography.body(colors.onSurface, fontSize: 13.5),
      decoration: InputDecoration(
        filled: true,
        fillColor: colors.background.withValues(alpha: 0.65),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.onSurface.withValues(alpha: 0.08)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.onSurface.withValues(alpha: 0.08)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.accent, width: 1.5),
        ),
        hintText: hint,
        hintStyle: LunaTypography.body(
          colors.onSurface.withValues(alpha: 0.48),
          fontSize: 12.5,
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      ),
    );
  }
}

// ── Empty / error state ───────────────────────────────────────────────────────
class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final PhaseColors colors;
  final VoidCallback? onRetry;

  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.colors,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.primary.withValues(alpha: 0.14),
                border: Border.all(color: c.primary.withValues(alpha: 0.24)),
              ),
              child: Icon(icon, size: 26, color: c.accent),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: LunaTypography.cardTitle(c.onSurface, fontSize: 20),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: LunaTypography.body(
                c.onSurface.withValues(alpha: 0.56),
                fontSize: 13,
                height: 1.5,
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 20),
              OutlinedButton(
                onPressed: onRetry,
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: c.primary.withValues(alpha: 0.35)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
                ),
                child: Text(
                  'Try again',
                  style: LunaTypography.label(
                    c.accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── Data model ────────────────────────────────────────────────────────────────
class _VersionEntry {
  final String id;
  final String version;
  final String description;
  final String url;
  final String date;

  const _VersionEntry({
    required this.id,
    required this.version,
    required this.description,
    required this.url,
    required this.date,
  });
}
