# Known issues

What is missing, untested, or tested in one place only.

- **Experimental**: tested on Preprod only, not audited, and not measured on a phone since sending was added.
- **The hidden words field empties itself** at the first key typed after it takes the keyboard again (iOS does this for
  every secure field): words typed in two goes, or after a look with the eye, are lost at the second go. Pasting is not
  affected.
- **At the largest accessibility text sizes** the Restore screen's row of OK, Back and Paste is wider than the screen.
- **Deleting the app leaves the wallet's key in the Keychain**: installed again, the app opens that wallet with no
  words typed, and with the default settings, as the settings go with the app: it reads the unshielded tokens from that
  first sync, even if the switch was off before. Logout deletes the key.
