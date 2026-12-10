# IIAS Server Authority (Experimental)

> **Experimental:** Roblox Server Authority is actively evolving. This package lives in `experimental/server-authority/` so standard client-authoritative games using Core IIAS pay zero code or runtime overhead.

## Required `Workspace` Settings

1. `Workspace.AuthorityMode = Enum.AuthorityMode.Server` (automatically enables `NextGenerationReplication`, `PlayerScriptsUseInputActionSystem`, `SignalBehavior = Deferred`, `UseFixedSimulation`, and `StreamingEnabled`).
2. Verify script-readable flags at startup with `IIASServerAuthority.ValidateEnvironment()`.

## How State Prediction Works

Roblox Server Authority only predicts instances under `Workspace`, and forbids calling `RunService:SetPredictionMode()` inside `BindToSimulation()` callbacks. `IIASServerAuthority` handles both rules automatically:

- **`SetupServer()`** clones your `ReplicatedStorage.Inputs` template into each joining `Player` AND creates one `Configuration` state carrier per `(Player, Context, Action)` under `Workspace.__IIAS_State.<User.Id>`.
- **`BindSimulation()` / `BindLoop()` / `ObserveClient()`** automatically start `StateStore.WatchClientCarriers()` on the client outside simulation, calling `RunService:SetPredictionMode(carrier, Enum.PredictionMode.On)` so every carrier enters `Enum.PredictionStatus.Predicted`.
- Each carrier holds at most **8 compact boolean/number attributes** (`_p`, `_a`, `_cd`, `_hd`, `_hc`, `_tc`, `_td`, `_bf`), staying well below Roblox's 64-attribute limit.

## Building with Rojo

```bash
rojo build default.project.json -o IIASServerAuthority.rbxm
```
