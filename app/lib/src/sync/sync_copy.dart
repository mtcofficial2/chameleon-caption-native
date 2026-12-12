/// Accurate privacy copy: photos, designs and templates sync when signed in;
/// video clips never leave the phone. (Fixes the web app's "photo stays on this device" text.)
class SyncCopy {
  static const photoSignedIn = 'This photo syncs to your account so your design opens on your other devices.';
  static const photoSignedOut = 'This photo is saved on this phone. Sign in to sync it with your designs.';
  static const video = 'Your video clip stays on this phone. It is never uploaded; only the design settings sync.';
  static String photo({required bool signedIn}) => signedIn ? photoSignedIn : photoSignedOut;
}

/// Decides what may be uploaded. Mirrors the core's local-only rule for video/*.
class SyncPolicy {
  static bool mayUpload(String contentType) => !contentType.startsWith('video/');
}
