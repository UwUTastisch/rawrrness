# 0012. Orphans instead of adoption

- Status: Accepted
- Date: 2026-11-27

## Context
A head session can crash or be removed while children run.

## Decision
Children are bound to their head (`BindsTo`) and stop with it, unless created with
`survive=yes`. Survivors keep running and `rawrr ls` flags them as orphans. `rawrr rm` on a
parent asks whether to remove the subtree. Stopping a pool slice still stops survivors.

Rejected: re-parenting orphans to another session ("adoption") — more rules, little gain.

## Consequences
Tested with `pool-check.sh`: the bound child stops with a crashed head, the survivor keeps
running and is flagged, stopping the pool stops it.
