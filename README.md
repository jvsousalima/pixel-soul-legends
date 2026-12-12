# Pixel Soul Legends

2.5D Pixel Art Tactical Idle Auto-Battler RPG built in strict Luau for Roblox.

**Stack:** `Luau (--!strict) · Rojo · Wally · Rokit · Selene · StyLua · Lune`

---

## Overview

Pixel Soul Legends is a modular, server-authoritative Roblox RPG featuring deterministic fixed-tick combat, a 4+1 party system, gacha with transparent pity/compliance, player-to-player trading with escrow, an anti-inflation auction house, guilds, raids, world bosses, and PvP.

## Key Features

- **Server-Authoritative Architecture:** Strict type/bounds validation, token-bucket rate limiting, per-player mutex locking (`PlayerLockService`), and `PolicyService` paid-random-item compliance (`ComplianceService`).
- **Deterministic Combat & Modes:** Fixed-tick `CombatEngine` supporting Campaign, Infinite Tower, Raids, World Boss, and PvP across up to 24 concurrent players.
- **Economy & Social Systems:** Bound vs. tradeable currency isolation, escrow-backed `TradeService`, `AuctionHouseService`, `GuildService`, and anti-alt trust scoring (`AntiAbuseService`).
- **Procedural 2.5D Pixel Art Fallback:** `PixelGridFactory` renders procedural pixel-grid sprites out of the box when `AssetRegistry` IDs are unset, swapping seamlessly to `ImageLabel` (`Pixelated`) once uploaded.
- **Automated Test Suite:** 35+ `.spec.luau` unit and integration specs covering core locks, combat math, gacha odds, trading, auction house, guilds, and UI logic.

## Toolchain & Setup

```bash
rokit install
wally install
rojo serve
```

Linting, formatting, and tests:

```bash
selene src tests
stylua --check src tests
```

## Transparency & Scope

Original IP RPG architecture developed with multi-agent AI-assisted engineering workflows, strict Luau typing, and automated `.spec.luau` verification.
