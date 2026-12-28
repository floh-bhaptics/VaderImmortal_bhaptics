# VaderImmortal_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

Intensity is 1.0 and there is no direction unless noted. `_l/r` means two events, one for each side. Events that are missing in the portal are skipped.

| Event | Plays when | Intensity, direction |
|---|---|---|
| `heartbeat` | Mod connected; every second below 35 % health | |
| `hit` | Player is hit | angle of the shot or blade, or of the red damage halo, or of the shooter if the halo shows the player |
| `lightsaber_l/r` | Lightsaber in the hand is on (both hands if both hold it), restarted every 180 ms | 0.35 - 1.0 by blade speed |
| `force_l/r` | Something is held or pulled with the Force, restarted every 980 ms | |
| `grab_l/r` | Hand grabs something, or a hold while climbing | |
| `saberclash_l/r` | Blade against blade | |
| `sabercut_l/r` | Blade begins to cut something | |
| `deflect_l/r` | Blaster shot is deflected | |
| `saberon_l/r`, `saberoff_l/r` | Lightsaber is switched on or off in the hand | |
| `saberthrow_l/r`, `forcethrow_l/r` | Lightsaber or something else is thrown with the Force (episodes II and III) | |
| `forcelightning_l/r` | Force lightning, restarted every 980 ms (episode III) | |
| `recoil_l/r` | Blaster or turret in the hand is fired (episode III) | |
| `holster_l/r`, `unholster_l/r` | Something is put on or taken from the belt | |
| `forcechoke` | Player is choked: camera shake, or the view gets dark, which counts for 2 s and then only while Vader lifts the player (episode III); restarted every 980 ms | |
| `land` | Landing after a fall | 0.4 - 1.0 by height |
| `explosion`, `rumble` | Camera shakes, from an explosion or anything else; `explosion` also when a bomb hurts the player, and for the Bright Star at the end of episode III | scale of the shake, 1.0 for bombs |
| `death` | Health reaches 0 | |

## How it works

The mod has no hooks. It reads the player, the hands and what they hold many times per second and compares the values with the last pass. The same `main.lua` runs in all episodes: a property that an episode doesn't have reads as nil, and the effect is skipped.

**UE4SS 3.0.1** needs two changes for this game, which `ue4ss\configure_ue4ss.ps1` makes. It keeps the original files as `*.bak`.
- `UE4SS_Signatures\FName_Constructor.lua`: the scan of UE4SS finds two candidates for `FName::FName(wchar_t*)` and gives up with "PS scan timed out". The script returns 0 for wrong matches and must never return nil: UE4SS leaves a nil on its Lua stack and then rejects all later matches as well.
- The hooks of UE4SS, its sample mods and the object cache are turned off, because the game crashes on startup otherwise.

**The game thread:** `ExecuteInGameThread` of UE4SS 3.0.1 waits for the next `ProcessEvent` call, but UE4SS never sees one here: it expects the function at entry 63 of the table of virtual functions, and in this game it is entry 64. `lib\game_thread.dll` (source: `native\game_thread.c`) runs the waiting functions from the game's message queue instead, about once per frame. It also corrects the entry, which is needed to call the game's functions, and writes what it finds to `game_thread.log` next to `main.lua`.

**Property names** have to be fixed text in the code. UE4SS 3.0.1 remembers the memory address of every name that is used as `object[name]`.

**Object references** are never kept between passes, because a stale one can crash the game.

## Building

Open `VaderImmortal_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which installs the mod into all three episodes (folder set in `GameLibrary` in the `.vcxproj`) and creates `release\VaderImmortal_bhaptics.zip`.

For a release, `MOD_VERSION` in `scripts\main.lua` has to match the release tag and `DEBUG` has to be `false`.

With `DEBUG = true`, effects and changed values are written to `Win64\UE4SS.log`. With `DEBUG_SCENES = true` as well, so are levels and cutscenes, but the game stutters a little every second. `TEST_CHAPTERS = true` unlocks all chapters in the main menu for testing; that is written to the save, so back up `%LOCALAPPDATA%\WKND\Saved\SaveGames` first. All three have to be `false` for a release.

## Credits

- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
