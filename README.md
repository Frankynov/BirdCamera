<img src="docs/icon.png" width="128" alt="">

# Bird Camera

A native Mac, iPhone and iPad app for the [My Naturewatch Camera](https://mynaturewatch.net), the wildlife camera you build yourself from a Raspberry Pi Zero. It collects the pictures, starts and stops the camera, and changes its settings.

![Three days of birds in Bird Camera on the Mac](docs/overview.jpg)

## Download

**[Download the latest release](https://github.com/Frankynov/BirdCamera/releases/latest)**.

You need macOS 14 or later, on a Mac with an Apple or Intel chip, and a camera running [My Naturewatch Camera Server](https://github.com/interactionresearchstudio/NaturewatchCameraServer) 1.7.

Unzip, drag **Bird Camera** to Applications and open it. macOS asks whether it may find devices on your local network: allow it, or the app can't reach the camera.

The app updates itself with the new releases published here. **Check for Updates…** is in the Bird Camera menu.

The iPhone and iPad app needs iOS 26 or later, and has to be [built from source](#building-from-source).

## Features

- **Collects by itself:** new photos and videos arrive in a folder of your choice, sorted by day. A picture is removed from the camera only once its copy has been checked. You can also leave everything on the camera.
- **See everything at once:** what is still on the camera shows right away, as a grid or a list, with the number of photos and videos and the progress of the download. Open a video before it has arrived: it comes first, and plays meanwhile.
- **Or only what you open:** turn off automatic downloads, and only the small pictures come by themselves. A video you open plays as it arrives, then you keep it or discard it. The settings show how much room the pictures and the cache take on your iPhone or iPad, and can free it without touching the camera.
- **A viewer made for it:** swipe from one picture to the next, pinch to zoom, pull down (or press Space on the Mac) to go back.
- **Capture:** photos or videos when something moves, or a timelapse.
- **Settings:** sensitivity, exposure, shutter speed, ISO and orientation, with a live view to judge the result.
- **After a battery change:** the camera forgets most of its settings. The app gives them back and starts the capture again, as long as it is open.
- **Room on the SD card:** tell the app how big the card is, and it shows about how much room is left. It warns you before the card is full, with a notification if you like, and can delete what it has already collected.
- **Save to Photos** with one click.
- **Find Camera:** searches your home network and lists the cameras it finds.
- **Easy on the battery:** the app asks the camera very little, and less still when its window is hidden. On the iPhone it asks nothing in the background, except a few times a day if you turn on the notification for a full card.

![Settings next to the live view](docs/adjust.jpg)

<img src="docs/iphone.jpg" width="560" alt="Bird Camera on the iPhone: the pictures, and the settings under the live view">

The birds in these screenshots are drawings.

## Connecting

1. Set up your camera and connect it to your Wi-Fi by following the [My Naturewatch instructions](https://mynaturewatch.net/make).
2. Open Bird Camera. It looks for `mynaturewatchcamera.local`.
3. If it doesn't find the camera, choose **Find Camera…** in the Camera menu.

If you use both the Mac and the iPhone, the Mac empties the camera and the iPhone only takes copies. You can change this in each app's settings.

The app talks only to your camera, over your own network, and to GitHub to look for updates (Mac only).

## Building from source

You need Xcode 26 or later.

```bash
./build.sh             # build/Bird Camera.app
./build.sh universal   # the same, for Apple and Intel chips
swift test
```

A copy you build yourself doesn't check for updates.

The iPhone and iPad app is in `iOS/`: open `BirdCameraMobile.xcodeproj` and choose your own development team.

To try the app without a camera (the drawings need Google Chrome):

```bash
python3 Tools/draw-birds.py /tmp/birds
python3 Tools/mock-camera.py /tmp/birds
```

Then set the camera address to `localhost:8099` in the app's settings.

## Credits

The camera and its software are the work of [My Naturewatch](https://mynaturewatch.net), a project by the Interaction Research Studio and the Design Products Programme at the Royal College of Art: [NaturewatchCameraServer](https://github.com/interactionresearchstudio/NaturewatchCameraServer) (GPL-3.0). Bird Camera is an independent companion app. It is not part of that project and contains none of its code.

Updates use [Sparkle](https://sparkle-project.org).

## License

[MIT](LICENSE)
