# Scheduled notifications are decoded with Gson after package replacement and boot.
-keepattributes Signature,*Annotation*
-keep,allowobfuscation class com.google.gson.reflect.TypeToken
-keep,allowobfuscation class * extends com.google.gson.reflect.TypeToken
-keep class com.dexterous.flutterlocalnotifications.models.** { *; }
