<img src="App/Assets.xcassets/AppIcon.appiconset/icon.png" width="96" alt="Phone Recorder icon">

# Phone Recorder

Record your iPhone or iPad screen, any cameras, a microphone and the phone's own sound at the same time. Each one is saved as its own file, so you decide what to show afterwards.

## Record

1. Turn on what you want: Screen, Front, Back, Ultra Wide, Telephoto, Microphone, Phone Sound.
2. Press the red button. If Screen is on, iOS asks you to confirm.
3. Open the app you want to show, and talk.
4. Come back and press stop.

You can turn feeds on and off while recording.

## Edit

- Tap a view while the video plays to cut to it, like a live switcher. Tap one while paused to change the current shot.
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

- Cameras only keep running behind other apps while a small floating window is showing. Here it is a slim timer. It appears in the screen recording, and tucking it off the edge pauses the camera.
- On iPhone, background camera access also needs the `voip` background mode. Apple intends that for calling apps, so App Review may object to it.
- One microphone records at a time.
- Some apps block their picture or sound from being recorded.
