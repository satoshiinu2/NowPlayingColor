# NowPlayingColor

A jailbreak tweak that lets you pick the text and icon colors of the
Lock Screen Now Playing player from Settings, using the stock system
color picker (`UIColorWell`, no Alderis dependency).

The stock player derives its foreground color from the wallpaper /
glass luminance. With a glass tweak such as Liquidass that can leave
black text and icons on a bright glass card (or the reverse), with no
setting in either tweak to change it. This tweak forces user-chosen
colors instead.

![NowPlayingColor](screenshot.jpg)

## Settings

Settings > NowPlayingColor, split by surface with a segmented
control: **Lock Screen**, **Control Center**, and **Island**
(Dynamic Island) each have their
own settings, and options that do not apply (a disabled surface,
or the picked colors while Color From Artwork is on) are dimmed.

Per surface:

- **Enabled** — Lock Screen on by default, Control Center off.
  Turning a surface off fully restores its stock colors after a
  respring.
- **Color From Artwork** — fill the text with the album artwork
  itself as a pattern (blurred and brightened), like the waveform
  masks the cover into its dots; icons take the cover's average
  color. Off by default.
- **Text Color** — title, artist, and elapsed/remaining time labels.
  The artist line keeps its dimmer alpha relative to the title.
- **Icon Color** — transport buttons, AirPlay/waveform icons, and
  the seek bar.
- **Background Color** — painted behind the player's content.
  Black by default; clear leaves the stock glass, a translucent
  color tints it. Each color row has its own switch; off leaves
  that element stock.

Shared:

- **Subtitle Opacity** — how dim the artist line is relative to
  the title (default 0.6).

Color changes apply immediately, no respring needed. Text and icon
default to `#E22400`; background defaults to black.

## How it works

Injected into SpringBoard and MediaRemoteUI: on iOS 16 the Lock
Screen player is hosted by the MediaRemoteUI process
(`MRUNowPlayingView` under `MRUCoverSheetView`), while the Control
Center player is in SpringBoard (verified on device with Frida;
1.0.0 injected into SpringBoard only and never reached the Lock
Screen player). Instead of hooking private classes by name, it
hooks the color setters of the stock controls (`UILabel`,
`UIButton`, `UIImageView`, `UISlider`) and substitutes the chosen
color only when the view lives inside a Now Playing /
media-controls subtree (on the cover sheet, unless Lock Screen
Only is off, which also keeps the Dynamic Island activity view
stock). The seek/volume sliders are `MRUSlider`, a `UIControl`
whose track and fill are plain `UIView`s, so those
`backgroundColor`s are substituted separately. Two more stock
mechanisms have to be neutralized for a chosen color to render
literally (both verified on device): many foreground elements
carry a `vibrantColorMatrix` `CAFilter` that re-derives the
rendered color from the backdrop (white text still rendered black
on bright glass), so that filter is stripped and blocked in
`CALayer setFilters:`; and the visible transport glyphs are
`MRUCAPackageView`s tinted directly by the system, so their
`tintColor` is substituted too. Views colored
before entering the hierarchy are caught in `didMoveToWindow`, and
the system resetting colors on track changes is caught by the
setter hooks. Album artwork is not a template image, so its tint
is unaffected.

Preferences live in the `com.satoshiinu.nowplayingcolor` domain;
colors are stored as `#RRGGBBAA` hex strings.

## Install

Download the `.deb` for your jailbreak from
[Releases](https://github.com/satoshiinu2/NowPlayingColor/releases)
(`iphoneos-arm64` for rootless, `iphoneos-arm` for rootful) and
install it with your package manager. Built for arm64, iOS 15+;
developed and tested on iOS 16.

## Build

```sh
./build.sh
```

Builds rootless (`iphoneos-arm64`) and rootful (`iphoneos-arm`)
packages into `packages/`. Requires [Theos](https://theos.dev).

## Development

Developed with AI assistance (Muse). The root causes — the Lock
Screen player living in MediaRemoteUI rather than SpringBoard, and
the `vibrantColorMatrix` filter re-deriving foreground colors from
the backdrop — were found by inspecting the live view hierarchy
with Frida on a real iPhone 8. Implementation and packaging were
done in collaboration with the AI, and the result was tested
on-device.

## License

MIT
