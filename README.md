<img src="App/Assets.xcassets/AppIcon.appiconset/icon.png" width="96" alt="Phone Recorder icon">

# Phone Recorder

Record your iPhone or iPad screen, any cameras, a microphone and the phone's own sound at the same time. Each one is saved as its own file, so you decide what to show afterwards.

## Record

1. Turn on what you want: Screen, Front, Back, Ultra Wide, Telephoto, Microphone, Phone Sound.
2. Press the red button. If Screen is on, iOS asks you to confirm.
3. A three-second countdown starts. Tap × to cancel or switch to the app you want to show. The recording is saved from zero onward.
4. Come back and press stop.

You can turn feeds on and off while recording. Phone Sound uses the screen sharing session. Turning Screen off also turns Phone Sound off. Turning Screen back on restores your sound preference.

## Recordings

Tap Select to share or delete several recordings at once. Share Edited prepares one finished file per recording. Share Originals keeps the separate feeds, numbered by recording. Deleting a recording removes its originals and edits.

## Edit

- Choose Solo, Inset or Split. Tap a feed to make it the main view. Tap the second feed to swap the two, or use the button beside the layout picker to choose a different second feed.
- Switch during playback to cut at that moment. Switch while paused to change the current shot.
- Tap the filmstrip to jump, swipe to scrub, or use the buttons beside Play to move between cuts.
- Drag to move, pinch to crop. Fit, fill and rotate each feed separately.
- Split, trim, delete, change speed, and set microphone and phone volume per shot.
- Choose tall, wide or square.
- Share the finished video or the original files with AirDrop, Photos, or Files (including iCloud Drive). Originals are also in the Files app under Phone Recorder.

## Build

Requires Xcode 27 and a device on iOS 27. The simulator has no cameras or screen capture.

```sh
brew install xcodegen
xcodegen generate
open PhoneRecorder.xcodeproj
```

Edit `project.yml`, not the Xcode project. `swift scripts/icon.swift <output.png>` redraws the icon.

## How it works

| Part | File |
| --- | --- |
| Screen and app sound (ScreenCaptureKit) | `App/Capture/ScreenCapture.swift` |
| Cameras (one, or several with multi-cam) | `App/Capture/CameraCapture.swift` |
| Microphone | `App/Capture/MicCapture.swift` |
| One file per feed, on a shared clock | `App/Capture/FeedWriter.swift` |
| Composition, sound mix, export | `App/Editor/Program.swift` |
| Picture rendering | `App/Editor/Compositor.swift` |

## Limits set by iOS

- The timer stays inside Phone Recorder. When a camera is recording, a red dot in Picture in Picture requests continued camera access in other apps. iOS controls the window size and background. The window may appear in recordings, and hiding it may pause the camera.
- This experimental TestFlight configuration uses the VoIP background mode for camera multitasking. Apple intends that mode for calling apps, which may affect App Review.
- One microphone records at a time.
- Some apps block their picture or sound from being recorded.
