# The JavaScript bridge is reached through @JavascriptInterface only; nothing
# here is obfuscated in the debug build, and release keeps its names because
# addDocumentStartJavaScript references them from a string.
-keepclassmembers class com.openmausbot.android.AndroidOgbBridge {
    public *;
}
-keepattributes JavascriptInterface
