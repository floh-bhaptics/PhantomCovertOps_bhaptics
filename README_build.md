# PhantomCovertOps_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

Intensity is 1.0 and there is no direction unless noted. `_l/r` means two events, one for each side. Events that are missing in the portal are skipped.

| Event | Plays when | Suggested length | Intensity, direction |
|---|---|---|---|
| `heartbeat` | Mod connected; every second below 35 % health | under 1000 ms | |
| `paddle_l/r` | **Repeats** every 180 ms while a blade is pulled through the water on that side | 200 ms | 0.25 - 1.0 by speed |
| `paddledip_l/r` | A blade enters the water | 100 - 200 ms | 0.4 - 1.0 by speed |
| `holsterpaddle` | Paddle taken or put back (left) | 200 - 300 ms | 1.0 taken, 0.7 put back |
| `holstersniper` | Sniper rifle (right) | same | same |
| `holstersmg` | SMG (right shoulder) | same | same |
| `holsterpistol` | Pistol (chest) | same | same |
| `holsterviewfinder` | Viewfinder (front left) | same | same |
| `holsterammo` | Magazine (front left) | same | 1.0 taken, 0.7 put back or restocked |
| `holsterthrowable` | Noisemaker, explosive, detonator (front right) | same | same |
| `grab_l/r` | Hand grabs anything else; second hand on something | 50 - 100 ms | 1.0, second hand 0.5 |
| `recoil_l/r` | Gun fired | 100 - 150 ms | SMG 0.6, pistol 0.7, sniper rifle and launcher 1.0; other hand 60 % of that |
| `reload_l/r` | Magazine goes into the gun in that hand | 100 - 200 ms | |
| `hit` | Player loses health | 200 - 400 ms | 0.5 - 1.0 by damage, angle |
| `death` | Player dies | any | |
| `hidden`, `visible` | Going into cover, leaving it | 300 - 500 ms | |
| `alerted` | A guard gets suspicious | 300 - 500 ms | angle of the guard |
| `spotted` | A guard or the helicopter has seen the player | 500 - 1000 ms | angle if known |
| `helicopter` | **Repeats** every 980 ms while the helicopter is within 90 m | 1000 ms | 0.2 - 1.0 by distance |
| `explosion` | Explosion within 150 m | 500 - 1000 ms | 0.25 - 1.0 by distance, angle |
| `collision` | Kayak hits something | 200 ms | 0.3 - 1.0 by speed, angle |
| `rumble` | Camera shake without an explosion | 500 ms | scale of the shake |

Directional patterns should be drawn on the **front** of the vest; the mod rotates them.

## How it works

The mod has no hooks. The blueprints of this game are compiled to C++, and that code calls its functions directly, so UE4SS wouldn't notice most of the calls. The mod reads the game's objects many times per second instead and compares the values with the last pass.

- **Player:** `BP_PhantomPawn_C`, only while the `GameState` is 40 (playing).
- **Paddling:** `IsInContactWithWaterSurface` and `CurrentAbsoluteVelocity` of both blades. The side is where the blade is, because the paddle can be held either way round.
- **Holsters:** `ActiveInteractiveComponent` of both hands. The outer of that component is the thing that is held, and the name of its class tells what it is. Other guns go by the slot of the loadout.
- **Pouches:** number of instances of the three magazine meshes, `CurrentThrowables`.
- **Recoil:** the number of bullets in `CurrentMagazine`, or in `PreviousMagazine` if the last shot threw it out.
- **Hits:** `CurrentHealth`. The compiled blueprint keeps the arguments of its last damage event as properties (`K2Node_ComponentBoundEvent_...`), which tell the direction. Collisions work the same way.
- **Hiding:** `KayakInCover`, or `playerInHidingSpot` of the enemy manager.
- **Guards:** `SuspicionState` and `AwarenessState` of all enemies, `Discovered` of the player.
- **Explosions:** new entries in `ExplosionList` of the explosion manager.
- **Direction:** relative to `VRRoot`, the origin of the VR view in the kayak, so looking around doesn't turn the effects.

Holster effects stay on the same side in the left-handed mode of the game.

`lib\game_thread.dll` (source: `native\game_thread.c`) is the same as in VaderImmortal_bhaptics. It runs the mod in the game thread and writes what it finds to `game_thread.log` next to `main.lua`.

**Property names** have to be fixed text in the code. UE4SS 3.0.1 remembers the memory address of every name that is used as `object[name]`.

**Object references** are never kept between passes, because a stale one can crash the game.

## Building

Open `PhantomCovertOps_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which
- copies `scripts\main.lua` and the DLLs into the game's `Mods\PhantomCovertOps_bhaptics\Scripts\` folder (path set in `GameWin64` in the `.vcxproj`)
- runs `ue4ss\configure_ue4ss.ps1`, which turns off the hooks, the GUI console and the sample mods of UE4SS and keeps the original files as `*.bak`
- adds the mod to `mods.txt` if needed
- creates `release\PhantomCovertOps_bhaptics.zip`

For a release, `MOD_VERSION` in `scripts\main.lua` has to match the release tag and `DEBUG` has to be `false`.

With `DEBUG = true`, effects and changed values are written to `Win64\UE4SS.log`.

## Credits

- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
