# JNI: whisper_jni.cpp looks up WhisperNative.Progress.onProgress(I)V by name at runtime,
# so R8 must not strip or rename the callback interface, its implementations, or the native bridge.
-keep class com.chameleon.chameleon_studio.WhisperNative { *; }
-keep interface com.chameleon.chameleon_studio.WhisperNative$Progress { *; }
-keep class * implements com.chameleon.chameleon_studio.WhisperNative$Progress { public void onProgress(int); }
