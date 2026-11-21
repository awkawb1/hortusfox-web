# MEMORY.md

Project context and decisions that aren't obvious from the code or commit messages alone — for whoever (human or Claude) picks this fork back up later. See `CLAUDE.md` for operating instructions and architecture; see `README.md` for user-facing docs.

## Fork purpose and workflow

This is `awkawb1/hortusfox-web`, a personal fork of `danielbrendel/hortusfox-web`, used to add features and self-host via the in-tree NixOS module. Upstream has a stated anti-AI-contribution policy, so nothing here is intended to be submitted back upstream — this fork is for personal use only.

Workflow: feature/fix work happens on `dev`; `main` is merged into only once a change has been verified (locally, and against the live deployment where relevant).

## Live deployment

Deployed to a real production host, `vault` (`plants.awkawb.cloud`), configured from a separate repo (`~/Code/NixOS/my-machines`, host config at `hosts/vault/hortusfox/default.nix`) using this repo's `nixosModules.default`. Not part of this repo's git history, so changes to the live config won't show up here.

## Production incidents (root-caused and fixed)

**Admin → Environment settings silently failed to save.** `app/migrations/verhist.json` (the framework's per-version migration-applied marker) wasn't in the NixOS module's `writableDirs`, so it never persisted across reboots/redeploys — every boot replayed `migrate:upgrade` from scratch and silently skipped version-specific schema upgrades whose version was falsely still marked applied in a since-wiped file. Fixed by adding `"app/migrations"` to `writableDirs` in `nixos-module/default.nix`.

**Timestamps displaying "in the future".** The framework's PDO connection (`vendor/.../asatru-php-framework/src/database.php`) sets MySQL's session `time_zone` from `.env`'s static `APP_TIMEZONE` *before* the Admin-configured `AppModel.timezone` is ever read. When the two didn't match, every `CURRENT_TIMESTAMP` SQL literal written into a `DATETIME`-typed column (not `TIMESTAMP`-typed — those self-correct) got permanently baked in at the wrong wall-clock value. Fixed going forward by matching `.env`'s `APP_TIMEZONE` to the Admin setting in the `my-machines` deploy config. Historical data was then corrected on the live DB via `CONVERT_TZ(col, '+00:00', '<tz>')` (needs MySQL's named-zone tables populated first via `mysql_tzinfo_to_sql`). Only `PlantsModel.last_edited_date`/`last_photo_date` and `InventoryModel.last_edited_date` actually needed correction — `last_watered`/`last_repotted`/`last_fertilised` looked like candidates (they do have a `CURRENT_TIMESTAMP` code path) but in practice were always written via a different, user-picked-date path instead (verified empirically: zero non-midnight values existed). Rows written right at the moment of the fix couldn't be separated by a timestamp cutoff alone (a corrupted pre-fix row can read later in the day than a correct post-fix one) — `PlantLogModel.updated_at` (`TIMESTAMP`-typed, immune to the bug) was used as ground truth to tell them apart.

## Notable design decisions

- **iCal feeds are two separate feeds**, not one combined feed: `GET /api/calendar/feed.ics` (`CalendarModel` entries) and `GET /api/tasks/feed.ics` (open `TasksModel` rows with a due date), each with its own "Subscribe" modal. Both reuse the existing `ApiModel` workspace token for auth rather than adding new auth. The task feed has no RRULE for recurring tasks — `recurring_time`/`recurring_scope` push `due_date` forward via a cronjob once it passes, so each occurrence is a single event that self-corrects on the client's next re-fetch, rather than a fixed recurring series.
- **"Back to list" on a plant's detail page** is context-aware (`?from=all` / `?from=search` / default to the plant's location) rather than always returning to the plant's assigned location.
