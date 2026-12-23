# BlitzRecorder App Review Notes

Use this as the source for App Store Connect review notes only after App Store
strategy is revisited. The current launch is a direct-download Mac DMG with
Stripe leftover for historical keys, Sparkle updates.

## macOS App

App name: BlitzRecorder
Bundle ID: `dev.blitzreels.blitzrecorder`

Do not submit the current macOS direct-download build to App Store review. It records the Mac screen, Mac camera, microphone, and system audio in the free 1080p tier, then uses a free website license key to unlock iPhone camera, 4K export, and 60 fps export.

Review path:

1. Launch BlitzRecorder on macOS.
2. Grant screen, camera, microphone, and system audio permissions when prompted.
3. Create or record a short take.
4. Export the take.
5. Confirm 1080p export does not require sign-in, subscription restore, or an account.

## iOS & iPadOS App

App name: BlitzRecorder Camera
Bundle ID: `dev.blitzreels.blitzrecorder.camera`

BlitzRecorder Camera is a complete standalone 4K creator camera and teleprompter recorder on iPhone and iPad, with optional local-network pairing for BlitzRecorder on Mac. No Mac or external hardware is required.

Standalone review path (on iPhone or iPad):

1. Install and open BlitzRecorder Camera on an iPhone or iPad.
2. Complete or skip the short introduction and grant Camera and Microphone access.
3. Tap the Teleprompter button in the top bar -> Load Sample -> Done to show the eye-level teleprompter over the live viewfinder.
4. Tap Record, optionally tap Mark moment or Pause/Resume, then tap Stop recording.
5. Open the Clips tab to play the clip, jump to marked moments, trim losslessly, Save to Photos, or Share.

Optional Mac pairing path:

1. Connect the iPhone or iPad and a Mac running BlitzRecorder to the same Wi-Fi network (or USB-C).
2. Choose the device as the camera in BlitzRecorder on Mac and tap Connect on the device (or enter the 6-digit code shown in the Mac Studio sheet).

The iOS app does not initiate purchases and does not include a paywall.

## Public URLs

- Marketing: `https://blitzrecorder.com`
- Privacy: `https://blitzrecorder.com/privacy`
- Terms: `https://blitzrecorder.com/terms`
- Support: `https://blitzrecorder.com/support`

## Notes

- Recordings are stored locally by default.
- The iOS app requires camera access and local network access.
- The iOS app declares microphone permission for optional source camera audio.
- The direct-download Mac app does not use StoreKit or BlitzReels entitlement checks. It validates BlitzRecorder license keys for iPhone camera, 4K, and 60 fps. New keys are free from blitzrecorder.com. Older paid Stripe keys still work.
