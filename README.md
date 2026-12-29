# Rift Atlas Deck Controls

Play [Rift Atlas](https://play.riftatlas.com/) on a Steam Deck with buttons instead of the trackpad.

Unofficial fan project. Not affiliated with Rift Atlas, Riot Games or Valve. Early version: try it in a Solo Room first.

## Install

In **Desktop Mode**, open **Konsole** and paste:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/temperinux/riftatlas-deck-controls/main/install.sh)
```

Then, once only:

1. Restart Steam and go back to Gaming Mode.
2. Open **Rift Atlas** in your library > controller icon > current layout > **Templates**.
3. Pick **Rift Atlas Deck Controls**, launch it and sign in.

No password needed. It installs the Chromium browser from Flathub if you don't have it, and keeps everything in your home folder. To update, run the same command again.

## Buttons

| Button | Action |
|---|---|
| D-pad | Move between cards |
| A (tap) | Play: units go to base, spells to the chain. On the board: exhaust / ready |
| A (hold) | Choose where to play: left battlefield, right battlefield or base |
| L2 + A | Auto Pay (pays only, then press A to play) |
| Y | Move a card on the board |
| B | Cancel |
| X | Resolve chain |
| L1 / R1 | Approve chain / pass focus. In the menu: left / right battlefield |
| L4 / R4 | End turn / confirm showdown |
| L5 / R5 | Rewind / switch seat |
| Left stick click | Draw |
| Right trackpad, R2 | Mouse, click and drag |
| Right stick click | Right click |

Playing a **Hidden** spell or gear to a battlefield puts it there face down, as the game does when you drag it.

## Remove

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/temperinux/riftatlas-deck-controls/main/install.sh) --uninstall
```

This also deletes the saved login. Remove the library entry in Steam by hand.

## How it works

A small browser extension that only runs on `play.riftatlas.com`. It clicks and drags cards for you, one action per press. It makes no decisions and collects no data.

Edit `extension/`, then run `python3 build/build.py` to regenerate `install.sh`.
