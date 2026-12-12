# Angler's Logbook (fishing add-on for Shroud of the Avatar)

Logs every fish you catch with its **location, bait, time of day, season, moon phase and depth**, and shows your catch rates in %.

## Install
1. Create a folder named `angler` in your Lua folder (type `/lua path` in game to find it) and copy
   every file from this `Angler` folder into it. You should have `<Lua folder>/angler/manifest.json`.
   The folder must be named `angler`: the game only loads a package whose folder matches its slug,
   and the pictures load from `angler/`.
2. Type `/lua reload`, then switch **Angler's Logbook** ON in the Add-on Manager.

Or download `angler-1.5.0.zip` from the release and unzip it into your Lua folder.

## Using it
A round hook button appears on your HUD: click it to open the logbook.

1. **Pick your bait** in the Bait dropdown. Until you do, it shows **PICK!** in red.
   A fish caught with no bait picked opens a *Which bait?* pop-up: your answer is saved on that catch
   and becomes the bait on the hook.
2. **Fish.** Every chat line `You gained an item (Bass (Fish)) from fishing.` is logged, together with
   the depth from `Your lure splashes down in water about 4 meters deep.` and the game clock.

| Part of the window | What it shows |
|---|---|
| Left list | Location → bait → Day / Night, with catch counts |
| Rates | Each fish caught for that choice: count, %, bait or day/night split, depth range |
| Fish detail (click a fish) | Day / night, time of day, season, moon phase, depth, bait and locations for that fish, as counts and % |
| Catches | The latest catches with their time-of-day, season and moon icons, depth and real time |
| Log tab | What the add-on did, lines it could not read, "Print each catch in chat", Export CSV |

Day = dawn, morning, midday, afternoon. Night = dusk, night, late night.

## Files written in your Lua folder
| File | Content |
|---|---|
| `angler-catches.csv` | Every catch, one line each: real time, day/night, period, season, moon, location, water, depth, bait, fish, category, count |
| `angler-export.csv` | (Export CSV) totals by location, bait, day/night and fish |

## Commands (optional)
| Command | What it does |
|---|---|
| `/angler` | Open / close the logbook |
| `/angler time` | Show the game clock as the add-on reads it |
| `/angler pick` | Open the *Which bait?* pop-up for catches waiting for a bait |
| `/angler test Bass (Fish)` | Log a pretend catch (it counts like a real one) |
| `/angler export` | Write `angler-export.csv` |

You can also bind a key in the Add-on Manager to open / close the logbook.

## Reset
Use **Reset location** (two clicks) for one location. To clear everything, close the game and delete
`SavedVariables/angler.account.json` (and `angler-catches.csv`) in your Lua folder.
