# Scheduled notifications are decoded with Gson after package replacement and boot.
-keepattributes Signature,*Annotation*
-keep,allowobfuscation class com.google.gson.reflect.TypeToken
-keep,allowobfuscation class * extends com.google.gson.reflect.TypeToken
-keep class com.dexterous.flutterlocalnotifications.models.** { *; }

# Keep Credential Manager, Google Sign-In Pigeon bridge, and Firebase Auth Custom Tabs handler under R8.
-keep class androidx.credentials.playservices.CredentialProviderPlayServicesImpl { *; }
-keep class androidx.credentials.playservices.CredentialProviderMetadataHolder { *; }
-keep class androidx.credentials.playservices.controllers.identityauth.HiddenActivity { *; }
-keep class io.flutter.plugins.googlesignin.** { *; }
-keep class com.google.firebase.auth.internal.GenericIdpActivity { *; }
-keep class com.google.firebase.auth.internal.RecaptchaActivity { *; }
