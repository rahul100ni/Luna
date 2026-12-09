import 'dart:convert';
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
import '../../core/services/admin_pin_service.dart';
import '../../core/services/deepseek_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/telemetry_service.dart';
import 'admin_pin_ui.dart';

// ── Firebase Realtime Database REST endpoints ────────────────────────────────
const _dbBase =
    'https://luna-8ce40-default-rtdb.asia-southeast1.firebasedatabase.app/luna/versions';

class VersionManagerScreen extends StatefulWidget {
  final PhaseColors colors;
  final VoidCallback onClose;
  const VersionManagerScreen(
      {super.key, required this.colors, required this.onClose});

  @override
  State<VersionManagerScreen> createState() => _VersionManagerScreenState();
}

class _VersionManagerScreenState extends State<VersionManagerScreen> {
  List<_VersionEntry> _versions = [];
  bool _loading = true;
  bool _timedOut = false;
  String? _error;

  // Admin Mode state (unlocked by tapping title 5 times)
  bool _isAdmin = false;
  int _tapCount = 0;
  DateTime? _lastTapTime;
  bool _verifyingAdminPin = false;

  // Telemetry state
  TokenMetrics _metrics = TokenMetrics.empty();
  bool _loadingMetrics = false;

  // Remote API Key state
  final _apiKeyCtrl = TextEditingController();
  bool _loadingApiKey = false;
  bool _obscureKey = true;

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
    _apiKeyCtrl.text = DeepSeekService.apiKey;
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

  // ── Secret 5-Tap Admin Unlock ─────────────────────────────────────────────
  Future<void> _onTitleTap() async {
    if (_verifyingAdminPin) return;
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
        setState(() => _isAdmin = false);
        _showSnack('Admin Mode Closed');
        return;
      }

      _verifyingAdminPin = true;
      try {
        final pinEnabled = await AdminPinService.isEnabled();
        if (!mounted) return;
        if (pinEnabled) {
          final unlocked = await showAdminPinGateDialog(
            context,
            colors: widget.colors,
          );
          if (!unlocked || !mounted) return;
        }
      } catch (_) {
        if (mounted) _showSnack('Could not verify Admin PIN');
        return;
      } finally {
        _verifyingAdminPin = false;
      }

      if (!mounted) return;
      setState(() => _isAdmin = true);
      _showSnack('Admin Mode Unlocked 🛠️');
      _fetchTelemetry();
      _fetchRemoteKey();
    } else if (_tapCount >= 3) {
      HapticFeedback.selectionClick();
    }
  }

  // ── Fetch Telemetry Metrics ───────────────────────────────────────────────
  Future<void> _fetchTelemetry() async {
    setState(() => _loadingMetrics = true);
    final metrics = await TelemetryService.fetchTokenMetrics();
    if (mounted) {
      setState(() {
        _metrics = metrics;
        _loadingMetrics = false;
      });
    }
  }

  // ── Fetch Remote API Key ──────────────────────────────────────────────────
  Future<void> _fetchRemoteKey() async {
    setState(() => _loadingApiKey = true);
    final key = await TelemetryService.fetchRemoteApiKey();
    if (mounted) {
      setState(() {
        if (key != null && key.isNotEmpty) {
          _apiKeyCtrl.text = key;
        } else {
          _apiKeyCtrl.text = DeepSeekService.apiKey;
        }
        _loadingApiKey = false;
      });
    }
  }

  // ── Save Remote API Key ───────────────────────────────────────────────────
  Future<void> _saveRemoteKey() async {
    final key = _apiKeyCtrl.text.trim();
    if (key.isEmpty) {
      _showSnack('Please enter a valid key');
      return;
    }

    setState(() => _loadingApiKey = true);
    // Always save locally immediately so AI works on this device right away
    DeepSeekService.setApiKey(key);

    final success = await TelemetryService.updateRemoteApiKey(key);
    if (success) {
      _showSnack('API key active & synced to all devices ✓');
    } else {
      _showSnack('API key saved locally on this device ✓');
    }
    if (mounted) setState(() => _loadingApiKey = false);
  }

  static bool _isValidHttpUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  // ── Open Link in External Browser ────────────────────────────────────────
  Future<void> _openInBrowser(String url) async {
    final trimmed = url.trim();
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

  // ── Fetch versions from Firebase REST API ─────────────────────────────────
  Future<void> _fetchVersions() async {
    setState(() {
      _loading = true;
      _timedOut = false;
      _error = null;
    });
    try {
      final res = await http
          .get(Uri.parse('$_dbBase.json'))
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
        final semverRegExp = RegExp(r'v?(\d+)\.(\d+)(?:\.(\d+))?(?:\.(\d+))?');
        list.sort((a, b) {
          final matchA = semverRegExp.firstMatch(a.version);
          final matchB = semverRegExp.firstMatch(b.version);

          if (matchA != null && matchB != null) {
            final aMajor = int.parse(matchA.group(1)!);
            final aMinor = int.parse(matchA.group(2)!);
            final aPatch = matchA.group(3) != null ? int.parse(matchA.group(3)!) : 0;
            final aSub = matchA.group(4) != null ? int.parse(matchA.group(4)!) : 0;

            final bMajor = int.parse(matchB.group(1)!);
            final bMinor = int.parse(matchB.group(2)!);
            final bPatch = matchB.group(3) != null ? int.parse(matchB.group(3)!) : 0;
            final bSub = matchB.group(4) != null ? int.parse(matchB.group(4)!) : 0;

            if (aMajor != bMajor) return bMajor.compareTo(aMajor);
            if (aMinor != bMinor) return bMinor.compareTo(aMinor);
            if (aPatch != bPatch) return bPatch.compareTo(aPatch);
            if (aSub != bSub) return bSub.compareTo(aSub);
          }
          final dtA = DateTime.tryParse(a.date)?.toUtc();
          final dtB = DateTime.tryParse(b.date)?.toUtc();
          if (dtA != null && dtB != null) return dtB.compareTo(dtA);
          return b.date.compareTo(a.date);
        });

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

  // ── Publish new version (Admin) ───────────────────────────────────────────
  Future<void> _publishVersion() async {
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
      final res = await http
          .put(
            Uri.parse('$_dbBase/$id.json'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'version': ver,
              'description': desc,
              'url': url,
              'date': DateTime.now().toUtc().toIso8601String(),
            }),
          )
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;
      if (res.statusCode == 200) {
        _verCtrl.clear();
        _descCtrl.clear();
        _urlCtrl.clear();
        setState(() => _showAddForm = false);
        _showSnack('$ver published successfully! 🎉');
        await _fetchVersions();
      } else {
        _showSnack('Failed to publish: HTTP ${res.statusCode}');
      }
    } catch (e) {
      _showSnack('Publish error: ${e.toString().split('\n').first}');
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  // ── Edit version (Admin) ──────────────────────────────────────────────────
  Future<void> _editVersion(
      _VersionEntry entry, String newVer, String newDesc, String newUrl) async {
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
      final res = await http
          .patch(
            Uri.parse('$_dbBase/${entry.id}.json'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'version': ver,
              'description': newDesc.trim(),
              'url': url,
            }),
          )
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;
      if (res.statusCode == 200) {
        _showSnack('Version updated ✓');
        await _fetchVersions();
      } else {
        _showSnack('Failed to update: ${res.statusCode}');
      }
    } catch (e) {
      _showSnack('Error updating: $e');
    }
  }

  // ── Delete version (Admin) ────────────────────────────────────────────────
  Future<void> _deleteVersion(_VersionEntry entry) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text('Delete ${entry.version}?',
            style: GoogleFonts.cormorantGaramond(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: widget.colors.onSurface)),
        content: Text('This will remove it from Firebase permanently.',
            style: GoogleFonts.dmSans(
                fontSize: 13,
                color: widget.colors.onSurface.withValues(alpha: 0.6))),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel',
                style: GoogleFonts.dmSans(
                    color: widget.colors.onSurface.withValues(alpha: 0.4))),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Delete',
                style: GoogleFonts.dmSans(
                    color: Colors.red, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final res = await http
          .delete(Uri.parse('$_dbBase/${entry.id}.json'))
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      if (res.statusCode == 200) {
        _showSnack('${entry.version} deleted');
        await _fetchVersions();
      } else {
        _showSnack('Failed to delete: ${res.statusCode}');
      }
    } catch (e) {
      _showSnack('Delete error: $e');
    }
  }

  // ── Download + install APK ────────────────────────────────────────────────
  Future<void> _downloadAndInstall(_VersionEntry ver) async {
    if (_isDownloading) return;
    final trimmedUrl = ver.url.trim();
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
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          msg,
          style: GoogleFonts.dmSans(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: const Color(0xFFF5F1FC),
          ),
        ),
        backgroundColor: const Color(0xFF2A1F3D),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
              child: Row(children: [
                IconButton(
                  icon: Icon(Icons.arrow_back_ios_rounded,
                      size: 18, color: c.onSurface.withValues(alpha: 0.45)),
                  onPressed: widget.onClose,
                ),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _onTitleTap,
                    child: Column(children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text('Luna Updates',
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.cormorantGaramond(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                    color: c.onSurface)),
                          ),
                          if (_isAdmin) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.amber.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: Colors.amber.withValues(alpha: 0.4)),
                              ),
                              child: Text('ADMIN',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.amber)),
                            ),
                          ],
                        ],
                      ),
                      Text(
                          _isAdmin
                              ? 'Admin console active'
                              : 'tap a version to install',
                          style: GoogleFonts.dmSans(
                              fontSize: 10,
                              color: _isAdmin
                                  ? Colors.amber.withValues(alpha: 0.7)
                                  : c.onSurface.withValues(alpha: 0.3))),
                    ]),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.refresh_rounded,
                      size: 20, color: c.onSurface.withValues(alpha: 0.4)),
                  onPressed: () {
                    _fetchVersions();
                    if (_isAdmin) {
                      _fetchTelemetry();
                      _fetchRemoteKey();
                    }
                  },
                ),
              ]),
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
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 60),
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
                      loading: _loadingApiKey,
                      obscure: _obscureKey,
                      colors: c,
                      onToggleObscure: () =>
                          setState(() => _obscureKey = !_obscureKey),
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

                    // 3b. Optional Local Admin PIN Lock
                    AdminPinManagementCard(
                      colors: c,
                      onFeedback: _showSnack,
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
                                      : Text('Publish Version to Firebase 🚀',
                                          style: GoogleFonts.dmSans(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                              color: Colors.white)),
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
                        emoji: '📵',
                        title: 'No internet connection',
                        subtitle:
                            'Connect to Wi-Fi or mobile data to fetch updates',
                        colors: c,
                        onRetry: _fetchVersions)
                  else if (_error != null)
                    _EmptyState(
                        emoji: '⚠️',
                        title: 'Something went wrong',
                        subtitle: _error!,
                        colors: c,
                        onRetry: _fetchVersions)
                  else if (_versions.isEmpty)
                    _EmptyState(
                        emoji: '🌙',
                        title: 'No updates yet',
                        subtitle: "You're on the latest build",
                        colors: c)
                  else
                    ..._versions.asMap().entries.map((entry) {
                      final i = entry.key;
                      final ver = entry.value;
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

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('⚡', style: TextStyle(fontSize: 16)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'AI Usage & Token Consumption',
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.cormorantGaramond(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: c.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (loading)
                const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.amber))
              else
                GestureDetector(
                  onTap: onRefresh,
                  child: Icon(Icons.refresh_rounded,
                      size: 16, color: Colors.amber.withValues(alpha: 0.8)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Aggregated telemetry reported from all installed devices',
            style: GoogleFonts.dmSans(
              fontSize: 11,
              color: c.onSurface.withValues(alpha: 0.45),
            ),
          ),
          const SizedBox(height: 14),

          // 3 Metric Stat Pillars
          Row(
            children: [
              Expanded(
                child: _MetricTile(
                  title: 'TODAY',
                  value: _formatNum(metrics.todayTokens),
                  subtitle: '${metrics.todayRequests} requests',
                  accentColor: Colors.amber,
                  colors: c,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MetricTile(
                  title: 'THIS WEEK',
                  value: _formatNum(metrics.weekTokens),
                  subtitle: 'past 7 days',
                  accentColor: c.accent,
                  colors: c,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MetricTile(
                  title: 'ALL-TIME',
                  value: _formatNum(metrics.totalTokens),
                  subtitle: '~\$${metrics.estimatedCostUsd.toStringAsFixed(3)}',
                  accentColor: const Color(0xFF4CAF87),
                  colors: c,
                ),
              ),
            ],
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
  final bool loading;
  final bool obscure;
  final PhaseColors colors;
  final VoidCallback onToggleObscure;
  final VoidCallback onSave;

  const _AdminApiKeyCard({
    required this.ctrl,
    required this.loading,
    required this.obscure,
    required this.colors,
    required this.onToggleObscure,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final c = colors;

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
              const Text('🔑', style: TextStyle(fontSize: 16)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Active DeepSeek API Key',
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.cormorantGaramond(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: c.onSurface)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Syncs via Firebase RTDB to all app users without exposing keys in git',
            style: GoogleFonts.dmSans(
                fontSize: 11, color: c.onSurface.withValues(alpha: 0.45)),
          ),
          const SizedBox(height: 12),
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
              hintText: 'sk-xxxxxxxxxxxxxxxxxxxxxxxx',
              hintStyle: TextStyle(
                  fontSize: 12, color: c.onSurface.withValues(alpha: 0.3)),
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
            onTap: loading ? null : onSave,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: c.primary.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.primary.withValues(alpha: 0.4)),
              ),
              child: Center(
                child: loading
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text(
                        'Sync Key to All Devices 🚀',
                        style: GoogleFonts.dmSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: c.accent),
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
              const Text('🧪', style: TextStyle(fontSize: 16)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Device Testing Controls',
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.cormorantGaramond(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: c.onSurface,
                  ),
                ),
              ),
              if (isUnlimited) ...[
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                    border:
                        Border.all(color: Colors.amber.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    'UNLIMITED',
                    style: GoogleFonts.dmSans(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      color: Colors.amber,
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

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: widget.isLatest
              ? c.primary.withValues(alpha: 0.3)
              : c.onSurface.withValues(alpha: 0.05),
        ),
      ),
      child: _editing
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                    child: Text('Edit ${widget.ver.version}',
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: c.onSurface)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 16),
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
                      child: GestureDetector(
                        onTap: () {
                          widget.onEdit(
                            _editVer.text.trim(),
                            _editDesc.text.trim(),
                            _editUrl.text.trim(),
                          );
                          setState(() => _editing = false);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            color: c.primary,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Center(
                            child: Text('Save Changes',
                                style: GoogleFonts.dmSans(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white)),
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
                                  borderRadius: BorderRadius.circular(10)),
                              child: Text('LATEST',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w800,
                                      color: c.accent,
                                      letterSpacing: 1)),
                            ),
                          Text(widget.ver.version,
                              style: GoogleFonts.dmSans(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: c.onSurface)),
                          if (dateStr.isNotEmpty)
                            Text(dateStr,
                                style: GoogleFonts.dmSans(
                                    fontSize: 11,
                                    color: c.onSurface.withValues(alpha: 0.3))),
                        ],
                      ),
                    ),
                    if (widget.isAdmin) ...[
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => setState(() => _editing = true),
                        child: Icon(Icons.edit_outlined,
                            size: 16, color: c.accent.withValues(alpha: 0.7)),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: widget.onDelete,
                        child: Icon(Icons.delete_outline_rounded,
                            size: 16, color: Colors.red.withValues(alpha: 0.6)),
                      ),
                    ],
                  ],
                ),

                if (widget.ver.description.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(widget.ver.description,
                      style: GoogleFonts.dmSans(
                          fontSize: 12,
                          color: c.onSurface.withValues(alpha: 0.4),
                          height: 1.5)),
                ],

                const SizedBox(height: 14),

                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: GestureDetector(
                        onTap: widget.anyDownloading ? null : widget.onInstall,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          decoration: BoxDecoration(
                            gradient: widget.isDownloading
                                ? null
                                : LinearGradient(colors: [
                                    c.primary.withValues(alpha: 0.85),
                                    c.secondary.withValues(alpha: 0.85)
                                  ]),
                            color: widget.isDownloading
                                ? c.primary.withValues(alpha: 0.08)
                                : null,
                            borderRadius: BorderRadius.circular(14),
                            border: widget.isDownloading
                                ? Border.all(
                                    color: c.primary.withValues(alpha: 0.2))
                                : null,
                          ),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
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
                                                      : null)),
                                          const SizedBox(width: 10),
                                          Text(
                                              widget.downloadProgress > 0
                                                  ? 'Downloading ${(widget.downloadProgress * 100).toStringAsFixed(0)}%'
                                                  : 'Starting...',
                                              style: GoogleFonts.dmSans(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w600,
                                                  color: c.accent)),
                                        ],
                                      )
                                    : Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.download_rounded,
                                              size: 16, color: Colors.white),
                                          const SizedBox(width: 8),
                                          Text('Install APK',
                                              style: GoogleFonts.dmSans(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: Colors.white)),
                                        ],
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: GestureDetector(
                        onTap: widget.onOpenBrowser,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 13),
                          decoration: BoxDecoration(
                            color: c.surface.withValues(alpha: 0.9),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: c.onSurface.withValues(alpha: 0.12)),
                          ),
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.open_in_new_rounded,
                                      size: 15, color: c.accent),
                                  const SizedBox(width: 6),
                                  Text('Browser',
                                      style: GoogleFonts.dmSans(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: c.onSurface)),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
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
      style: GoogleFonts.dmSans(fontSize: 13, color: colors.onSurface),
      decoration: InputDecoration(
        filled: true,
        fillColor: colors.background.withValues(alpha: 0.6),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: colors.accent, width: 1.5)),
        hintText: hint,
        hintStyle: TextStyle(
            fontSize: 12, color: colors.onSurface.withValues(alpha: 0.28)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );
  }
}

// ── Empty / error state ───────────────────────────────────────────────────────
class _EmptyState extends StatelessWidget {
  final String emoji;
  final String title;
  final String subtitle;
  final PhaseColors colors;
  final VoidCallback? onRetry;

  const _EmptyState({
    required this.emoji,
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
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(emoji, style: const TextStyle(fontSize: 40)),
          const SizedBox(height: 14),
          Text(title,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: c.onSurface)),
          const SizedBox(height: 5),
          Text(subtitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 12,
                  color: c.onSurface.withValues(alpha: 0.38),
                  height: 1.5)),
          if (onRetry != null) ...[
            const SizedBox(height: 22),
            GestureDetector(
              onTap: onRetry,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
                decoration: BoxDecoration(
                  color: c.surface.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text('Try again',
                    style: GoogleFonts.dmSans(
                        fontSize: 13,
                        color: c.onSurface.withValues(alpha: 0.55))),
              ),
            ),
          ],
        ]),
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
