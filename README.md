# Switchboard

Turns the Agent Keys on a Work Louder Codex Micro into live status lights and jump keys for [Rex](https://www.superlogical.com/rex/docs) terminal sessions, on this Mac and on other machines Rex can reach. It also switches the pad's layer to match the app in front. Works with any program that reports its status to Rex, such as Claude Code and Codex CLI.

Switchboard talks to the pad directly, over USB or Bluetooth. Work Louder's Input app is needed only to set up or edit layers and to update the pad's firmware; it can stay closed the rest of the time. Switchboard is not made by Work Louder, OpenAI or the makers of Rex.

## Keys on the Rex layer

| Control | Does |
|---|---|
| A1-A6 | Tap: jump to that session. Tap again: next tab. Hold: pin the session on screen to this key, or unpin it |
| Key 1 | Tap: jump to the pane that has waited longest for an answer, on any machine, or else to a finished one you haven't opened. Hold: show which session is on which key |
| Key 2 | Press Enter in the pane on screen, only if Rex is in front and nothing is still switching |
| Key 3 | Esc |
| Key 4 | New tab |
| Mic | Dictation shortcut, held while the key is held |
| Send | Enter |
| Dial | Clockwise scrolls down, counterclockwise scrolls up, in a shell or a full-screen program. Press for the latest output |
| Stick | Move to the pane in that direction. If Input is open, it shows its own radial menu while you push |

| Light | Meaning |
|---|---|
| Amber | Waiting for you |
| Red | Error |
| Blue | Working |
| Green | Finished, not opened yet |
| White | Idle, or finished and opened |
| Dim white | No status reported |
| Pulsing | On screen now |

Keys without a pin fill themselves. A waiting session can take the key of the least recently active session.

## Keys on the General layer

Optional, for every other app. The app keys and one stick direction need the bridge; the rest works without it.

| Control | Does |
|---|---|
| A1-A6 | Open the apps listed in your config |
| Key 1 | Tap: copy. Double tap: paste |
| Key 2 | Cmd+Enter |
| Key 3, Key 4 | Esc, new tab |
| Mic, Send | Dictation shortcut, Enter |
| Dial | Volume. Press to mute |
| Stick | Up: jump to the Rex pane that has waited longest for an answer, or else to a finished one you haven't opened, or else just open Rex (needs the bridge). Down: copy an area of the screen. Left and right: previous and next window of the current app |

## Requirements

- macOS, the Rex app and its `rex` command
- Work Louder Input 1.2.0 or later, for setup, with the pad connected over USB
- Xcode 26 or later, to build it. It uses no other packages

Tested with Rex 1.0.2, Input 1.2.0 and pad firmware 0.7.0.

## Setup

```sh
./build.sh
mkdir -p ~/.config/switchboard
cp -n config.example.json ~/.config/switchboard/config.json
```

`build.sh` puts `Switchboard.app` in `~/Applications`.

Edit `~/.config/switchboard/config.json` before you add the layer:

- `hosts`: other machines, as the names you use with `rex -S NAME`
- `legend`: where the on-screen key map sits: `bottom-right`, `bottom-left`, `top-right`, `top-left`, or `false` for none
- `layers`: which pad layer each app uses, by bundle ID and layer number, counting from 1. Add `"default"` for every other app; without it, other apps leave the layer alone. The numbers change if you add or delete layers
- `apps`: up to six app paths for the General layer. They are written into the layer when you add it
- `holdMs`: how long a hold is before it pins
- `dictationKeys`: your dictation app's shortcut, as Input keycodes. It is written into the layer, so change it later in Input, in the action named "Dictate"

Then:

```sh
switchboard=~/Applications/Switchboard.app/Contents/MacOS/switchboard
"$switchboard" pair                 # approve the request in Input
"$switchboard" add-layer rex        # once; a second run adds a second copy
"$switchboard" add-layer general    # optional
cat rex/bindings.lua >> ~/.config/rex/init.lua
rex config check && rex config reload
"$switchboard" install              # starts now and at login
```

macOS asks for two permissions:

- **Control Rex:** jumping depends on it.
- **Input Monitoring:** macOS requires it for any app that talks to a keyboard. Switchboard opens only the Codex Micro and ignores its ordinary key reports. Turn it on in System Settings > Privacy & Security > Input Monitoring.

After that, quit Input and turn off its start at login. If both are open, the app keys are handled twice.

The bridge switches layers itself, so you don't need app links in Input. Deleting a linked layer in Input 1.2.0 can leave a dead link that stops switching.

## Safety

- The bridge sends one kind of input: Enter, from Key 2, to the pane it has just confirmed is on screen. If anything is uncertain, the press is dropped.
- For five seconds after a failed jump, Key 2 does nothing.
- The Send key is a plain Enter from the pad and has no such check.
- The pairing token is kept in the macOS Keychain.

## If something is off

The log is `~/Library/Logs/switchboard.log`. If the bridge stops, the last colors stay lit until it returns. If the pad is connected but silent, which can happen over Bluetooth after a sleep, the bridge logs "The pad is not answering" and connects afresh every few seconds until it answers. `"$switchboard" uninstall` stops it and removes it from login.

After changing the code, run `swift test`, then `./build.sh` and `"$switchboard" install` again. macOS may ask for the permissions again, because they belong to that exact build. To avoid that, set `SIGN_IDENTITY` to one of your code signing identities when you run `build.sh`.

## Credits

The `pair` and `add-layer` commands follow the protocol of Work Louder's [InputKit](https://github.com/worklouder/input-kit). The direct connection uses the pad's own messages, which Work Louder has not documented, so a firmware update could change them.

## License

[MIT](LICENSE)
