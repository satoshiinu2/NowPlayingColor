# NowPlayingColor

Customize the appearance of the iOS Now Playing interface. Choose
independent colors for text, icons, and backgrounds across the
Lock Screen, Control Center, and Dynamic Island, using the system
color picker (`UIColorWell`, no Alderis dependency).

The stock player derives its foreground color from the wallpaper /
glass luminance. With a glass tweak such as Liquidass that can leave
black text and icons on a bright glass card (or the reverse), with no
setting in either tweak to change it. This tweak forces user-chosen
colors instead.

![NowPlayingColor](screenshot.jpg)

## Settings

Settings > NowPlayingColor. **Lock Screen**, **Control Center**, and
**Island** (Dynamic Island) each have their own settings, switched
with a segmented control. Options that do not apply (a disabled
surface, or the picked colors while Color From Artwork is on) are
dimmed.

Per surface:

- **Enabled** — Lock Screen on by default, Control Center and
  Island off. Turning a surface off restores its stock colors
  after a respring.
- **Color From Artwork** — the artwork is enlarged, blurred, and
  saturated once per track, and the result fills the text and seek
  bar as a gradient aligned across the whole player card, like the
  waveform masks the cover into its dots. Icons take the cover's
  average color. Off by default.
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

Color changes apply immediately. Enabling or disabling a surface
takes effect after a respring. Text and icon default to `#E22400`;
background defaults to black.

## How it works

### Process architecture

Injected into SpringBoard and MediaRemoteUI: on iOS 16 the Lock
Screen player is hosted by the MediaRemoteUI process
(`MRUNowPlayingView` under `MRUCoverSheetView`), while the Control
Center player is in SpringBoard (verified on device with Frida;
1.0.0 injected into SpringBoard only and never reached the Lock
Screen player).

### Color override mechanism

Instead of hooking private classes by name, it hooks the color
setters of the stock controls (`UILabel`, `UIButton`,
`UIImageView`, `UISlider`) and substitutes the chosen color only
when the view lives inside a Now Playing / media-controls subtree
belonging to an enabled surface. The seek/volume sliders are
`MRUSlider`, a `UIControl` whose track and fill are plain
`UIView`s, so those `backgroundColor`s are substituted separately.
Album artwork is not a template image, so its tint is unaffected.

### System color reset handling

Two stock mechanisms have to be neutralized for a chosen color to
render literally (both verified on device): many foreground
elements carry a `vibrantColorMatrix` `CAFilter` that re-derives
the rendered color from the backdrop (white text still rendered
black on bright glass), so that filter is stripped and blocked in
`CALayer setFilters:`; and the visible transport glyphs are
`MRUCAPackageView`s tinted directly by the system, so their
`tintColor` is substituted too. Views colored before entering the
hierarchy are caught in `didMoveToWindow`, and the system resetting
colors on track changes is caught by the setter hooks.

Preferences live in the `com.satoshiinu.nowplayingcolor` domain;
colors are stored as `#RRGGBBAA` hex strings.

## Install

Download the `.deb` for your jailbreak from
[Releases](https://github.com/satoshiinu2/NowPlayingColor/releases)
(`iphoneos-arm64` for rootless, `iphoneos-arm` for rootful) and
install it with your package manager. Built for arm64, iOS 15+;
developed and tested on an iPhone 8 running iOS 16.7.16.

## Build

```sh
./build.sh
```

Builds rootless (`iphoneos-arm64`) and rootful (`iphoneos-arm`)
packages into `packages/`. Requires [Theos](https://theos.dev).

## Development

Developed and tested on a real iPhone 8 running iOS 16.7.16. Root causes
and implementation details were investigated using Frida and runtime
view hierarchy inspection. Developed with AI assistance (Muse).

## License

MIT
