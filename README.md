# Coffee to Go (SwiftBar plugin)

Formerly "Keep Awake".

A macOS menu bar item that keeps the Mac awake for 30 min, 1 h, 2 h, 4 h or until you turn it off, even with the lid closed. It uses `pmset -a disablesleep`. A safety system turns sleep back on when the battery gets low or the Mac gets too hot. It can also send alerts to your phone.

- Menu bar icons: moon = normal sleep. Cup with a countdown = kept awake. Exclamation mark = kept awake with a warning. Triangle = something went wrong (open the menu).
- It checks every 30 s, so timers and safety stops act within about 30 s.

## The menu

- **While sleep is normal:** Keep awake 30 minutes, 1 hour, 2 hours, 4 hours, or until I stop.
- **While kept awake:** Stop now, Add 30 minutes, Add 1 hour, Keep awake until I stop. In "until I stop" mode, the add buttons become Stop in 30 minutes and Stop in 1 hour.
- **Safety line:** "Safe · lid closed · heat normal", or "Check warnings" with the warnings listed at the top of the menu.
- **Settings:** the full status (time left, power source and battery stop, lid, heat and tier, phone alerts), the heat protection tiers and, when phone alerts are on, a test alert. The battery level itself isn't shown, since macOS already shows it in the menu bar.

### Menu bar icon

Pick a style under **Settings › Menu bar icon**; each row shows both icons side by side (awake, then sleep normal). The icon is always white.

| Style | While awake | While sleep is normal |
| --- | --- | --- |
| Cup and saucer (default) | `cup.and.saucer.fill` | `moon.zzz` |
| Coffee to go | drawn to-go cup, filled | drawn to-go cup, outline |
| Mug | `mug.fill` | `mug` |
| Hot cup | `cup.and.heat.waves.fill` | outline of the same |
| Bolt | `bolt.fill` | `bolt.slash` |
| Eye | `eye.fill` | `eye.slash` |
| Sun and moon | `sun.max.fill` | `moon.zzz` |

To add your own, add a line to `ICON_STYLES` in the script with any [SF Symbol](https://developer.apple.com/sf-symbols/) names. The to-go cup is drawn by the script (a small PNG inside it) because the SF bag-and-cup symbol is too wide for a crowded menu bar.

### Upgrading from "Keep Awake"

Delete `keep-awake.30s.sh` from your plugin folder and add `coffee-to-go.30s.sh`. Settings and history move to the new folder by themselves. A hotspot password saved as "Keep Awake hotspot" still works. The sudoers rule is unchanged.

## 1. Install SwiftBar

```bash
brew install --cask swiftbar
```

(Or download it from swiftbar.app.) Open it and pick a plugin folder when asked, for example `~/SwiftBarPlugins`. Turn on "Launch at login" in its settings.

## 2. Allow `pmset disablesleep` without a password

This lets your user run exactly these two commands as admin without a password, and nothing else:
`/usr/bin/pmset -a disablesleep 1` and `/usr/bin/pmset -a disablesleep 0`.
sudo matches the full command line, so other arguments are refused.

Write the rule to a temporary file:

```bash
printf '%s ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n' "$(whoami)" > /tmp/keep-awake
```

Check its syntax. It must print `parsed OK`:

```bash
sudo visudo -cf /tmp/keep-awake
```

Install it with the right owner and permissions:

```bash
sudo install -m 0440 -o root -g wheel /tmp/keep-awake /etc/sudoers.d/keep-awake && rm /tmp/keep-awake
```

Test it. This must not ask for a password:

```bash
sudo -n /usr/bin/pmset -a disablesleep 0 && echo works
```

To remove the rule later:

```bash
sudo rm /etc/sudoers.d/keep-awake
```

## 3. Add the plugin

Copy `coffee-to-go.30s.sh` into your SwiftBar plugin folder and make it executable:

```bash
cp coffee-to-go.30s.sh ~/SwiftBarPlugins/ && chmod +x ~/SwiftBarPlugins/coffee-to-go.30s.sh
```

Keep the `.30s` in the file name; it sets the refresh interval.

## Safety system

While the Mac is kept awake, the plugin checks battery, lid and heat. The limits are set at the top of the script:

| Setting | Default | What it does |
| --- | --- | --- |
| `BATT_WARN` | 35 | On battery at or below this %: warning |
| `BATT_STOP` | 20 | On battery at or below this %: sleep turns back on |
| `LID_BATT_MAX_MIN` | 480 (8 h) | Lid closed on battery this many minutes: sleep turns back on (`0` = off) |

Keeping the Mac awake with the lid closed is the main use, so a closed lid on its own never triggers a warning.

### Closing the lid: lock and screen off

With sleep disabled, closing the lid no longer puts the Mac to sleep, so macOS wouldn't lock it either. While the Mac is kept awake, a small background check (every 2 s) acts when the lid closes. Under **Settings › When the lid closes**, tick either or both (both are on by default):

- **Lock the screen:** locks right away, like Control-Command-Q. Turning the display off alone doesn't lock, because macOS allows a short grace period. Uses the developer tools' `python3` to call the system lock; without the developer tools this option does nothing (no install prompt).
- **Turn the screen off:** `pmset displaysleepnow`.

Each lid close is noted in History. The check stops on its own once sleep is back to normal.

## Heat protection tiers

Choose one in the menu under **Heat protection**. The choice is remembered. "Warm", "hot" and "critical" are macOS's thermal states fair, serious and critical, the same signal macOS uses to slow the Mac down.

| Tier | Warm | Hot, lid open | Hot, lid closed | Critical |
| --- | --- | --- | --- | --- |
| Strict | Warning | Sleep back on | Sleep back on | Sleep back on |
| Balanced (default) | — | Warning | Sleep back on | Sleep back on |
| Relaxed | — | Warning | Warning | Sleep back on |

Critical heat always turns sleep back on, whatever the tier.

## Phone hotspot (optional)

Tick **Connect to hotspot when awake** in the menu: starting it then joins your phone's hotspot, and when sleep turns back on (timer, Stop, or a safety stop) the Mac leaves it again by turning Wi-Fi off and on, so it rejoins your usual Wi-Fi. If the Mac was already on the hotspot when keep-awake started, it stays on it.

Setup, once:

1. Join the hotspot once by hand, so it's a saved network.
2. Save its exact name (as shown in Wi-Fi settings) for the plugin:

   ```bash
   printf '%s\n' "<hotspot name>" > ~/Library/Application\ Support/CoffeeToGo/hotspot-name
   ```

3. macOS won't let scripts join a network without its password, so store the hotspot password in your login keychain. This asks for the password; it never appears on screen or in your shell history:

   ```bash
   security add-generic-password -s "Coffee to Go hotspot" -a "<hotspot name>" -w
   ```

4. In Wi-Fi settings, set the hotspot's **Auto-Join** off, so that after Wi-Fi off and on the Mac doesn't pick the hotspot again.

The plugin tells a hotspot apart by its address (172.20.10.1, the iPhone Personal Hotspot default), since macOS hides Wi-Fi names from scripts. If joining fails, for example because Personal Hotspot is off, you get a notification.

## Phone alerts (optional)

Warnings and safety stops always appear as Mac notifications. To also get them on your phone, pick a method under **Settings › Send phone alerts via**, then use **Send a test alert**:

- **Reminders** (default): each alert becomes a reminder in a "Coffee to Go" list, due 30 s later. iCloud syncs it to your iPhone, which notifies you. Apple only, no extra app or account. The first alert asks once to let SwiftBar use Reminders. Sync usually takes seconds, sometimes a minute, and the Mac shows the reminder too. Clear old ones by deleting the list's done items.
- **ntfy** (fastest): install the [ntfy](https://ntfy.sh) app, pick a long random topic (for example from `openssl rand -hex 16`), subscribe to it in the app, and set `NTFY_TOPIC="<your topic>"` at the top of the script. Anyone who knows the topic can read the alerts, so keep it unguessable, and don't commit it to a public repo.
- **Off**: Mac notifications only.

AirDrop can't be used: it needs someone to pick the phone and to accept on it.

## History

**Settings › History** shows the last 15 events, newest first: when keep-awake started and for how long, added time, stops (by you, timer, or a safety stop, with the reason), every warning, heat tier changes, and joining or leaving the hotspot. **Open full history** opens the whole log (`~/Library/Application Support/CoffeeToGo/history.log`, last 1000 lines kept).

## Limits

- The timer and the safety checks run inside SwiftBar. If you quit SwiftBar, or it crashes, sleep stays off until you choose "Turn sleep back on" or run `sudo pmset -a disablesleep 0`.
- With the lid closed and sleep disabled, the Mac stays fully on and uses battery the whole time.
- If a submenu turns grey and won't open after you change a setting, SwiftBar kept a stale menu: quit SwiftBar and open it again.

## License

[GPL-3.0-or-later](LICENSE). You may use, change and share this plugin. If you distribute a changed version, it must also be under the GPL with its source available.
