---
layout: home

hero:
  name: Illusion's InputActionSystem
  text: Native IAS, built for production.
  tagline: A lean, strictly typed Luau framework over Roblox's Input Action System — with IAM adoption, gameplay mechanics, DataStore serialization, and experimental Server Authority support.
  image:
    src: /logo.png
    alt: IIAS Logo
  actions:
    - theme: brand
      text: Get Started
      link: /guide/getting-started
    - theme: alt
      text: API Reference
      link: /api/IIAS
    - theme: alt
      text: Server Authority (Experimental)
      link: /guide/server-authority

features:
  - title: True Native IAS Hierarchy
    details: Adopts Studio's edit-time Input Action Manager trees under ReplicatedStorage/Inputs using real InputContext > InputAction > N InputBindings — preserving PreferredBinding, InputActionLabel, Priority, Sink, and multi-device aggregation.
  - title: Gameplay Input Mechanics
    details: Adds everything native IAS intentionally omits — Hold vs Toggle modes, Hold-to-Charge with progress signals, timed and manual Cooldowns, Input Buffering, Multi-Tap, and Scriptable binding injection.
  - title: DataStore-Ready Sparse Profiles
    details: Exports only what players changed from defaults as pure primitive JSON-safe tables with SchemaVersion migrations, multi-place UpdatedAt last-write-wins merging, and cross-place unknown override preservation.
  - title: Conflicts, Rebinding & Presets
    details: Built-in collision scanning across contexts with Swap, UnbindOther, Warn, and Block policies, interactive CaptureInput listening (with modifiers & Roblox-reserved key filtering), and named control presets.
  - title: Experimental Server Authority
    details: Dedicated rollback-safe runtime in experimental/server-authority/ running inside RunService:BindToSimulation() with Workspace predicted Configuration carriers, synchronized time()/dt, and RenderStepped visual observers.
  - title: Half the Bloat, Strict Luau
    details: Metatable OOP replaces per-action closures and legacy shadow-table diffing, cutting v1.x boilerplate in half while delivering strict Luau types across every module.
---
