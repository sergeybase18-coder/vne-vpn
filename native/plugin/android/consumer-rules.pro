# gomobile JNI looks up these generated Java names from native code.
-keep class go.** { *; }
-keep class vnecore.** { *; }
-keepclasseswithmembers class * { native <methods>; }
