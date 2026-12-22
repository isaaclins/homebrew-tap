# isaaclins/homebrew-tap

My Homebrew tap. For now it holds one cask, [FreeFirewall](https://github.com/isaaclins/freefirewall), my per-app firewall for macOS.

## FreeFirewall

```sh
brew install --cask isaaclins/tap/freefirewall
```

Then open FreeFirewall and approve the two prompts it shows on first launch (the network extension and the background helper).

### Installed as `freesnitch`

FreeFirewall used to be called FreeSnitch, and so did this cask. Move over once with:

```sh
brew update
brew reinstall --cask freefirewall
```

`brew update` moves the install to the new cask name, and the reinstall puts FreeFirewall.app in place of FreeSnitch.app. Your rules and settings stay. `brew upgrade --greedy` is not enough when the app has already updated itself: Homebrew then sees the newest version and leaves the old file name.

If you want to uninstall, do the reinstall first too. Homebrew uninstalls with the steps it saved when you installed, and the ones saved under the old name don't know that the app now runs as FreeFirewall.

### Updates

FreeFirewall updates itself, so a plain `brew upgrade` leaves it alone, like every other self-updating app. `brew upgrade --greedy` moves the Homebrew copy to the newest release too. An upgrade replaces the app in place and keeps the firewall running; Homebrew quits FreeFirewall for the swap and opens it again afterwards. Homebrew asks for your password once during it, because the cask's uninstall step needs administrator rights on a real uninstall and Homebrew can't tell the two apart before it asks.

### Already installed from the disk image

Let Homebrew take over the copy you have:

```sh
brew install --cask --adopt isaaclins/tap/freefirewall
```

### Uninstalling

Start in the app: **FreeFirewall > Settings > Uninstall**, then restart your Mac. Only FreeFirewall itself can remove its network extension, so Homebrew refuses to uninstall it while macOS still lists the extension. After the restart:

```sh
brew uninstall --cask freefirewall          # keeps your rules for a later reinstall
brew uninstall --cask --zap freefirewall    # also deletes your rules and settings
```

The uninstall stops FreeFirewall's helper and empties its `pf` anchor, the same way FreeFirewall's own uninstaller does. It never turns `pf` off and never edits `/etc/pf.conf`, so your Mac's network keeps working afterwards.

## How the cask is kept current

FreeFirewall's release script bumps the version and checksum here after each release. `tests/freefirewall_uninstall_test.sh` checks the uninstall steps against a fake system, and CI runs it together with `brew style` and `brew audit` on every push.

## License

[MIT](LICENSE)
