# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

HortusFox, a self-hosted PHP/MariaDB plant-management app, built on **Asatru PHP** (`danielbrendel/asatru-php-framework`, vendored under `vendor/`) — a lightweight custom MVC framework, *not* Laravel/Symfony. This repo (`awkawb1/hortusfox-web`) is a personal fork of `danielbrendel/hortusfox-web`: feature work happens on `dev`, merged into `main` only once verified; it is not intended to be submitted upstream (upstream has a stated anti-AI-contribution policy).

## Commands

```sh
# Install PHP deps (composer.json pins php ^8.3)
composer install

# Frontend bundle (webpack -> public/js/app.js), source at app/resources/js/app.js
npm run build       # production
npm run watch       # dev, rebuild on change

# Run the app with the built-in dev server
php asatru serve    # http://localhost:8000

# Database migrations / seeding (fresh install)
php asatru migrate:fresh
php asatru plants:attributes   # seeds PlantDefAttrModel - required for "Set watered/repotted/fertilised" etc. to appear at all
php asatru calendar:classes    # seeds CalendarClassModel

# Tests (phpunit.xml: bootstrap app/tests/bootstrap.php)
"vendor/bin/phpunit" --stderr                        # all tests
"vendor/bin/phpunit" --stderr --testsuite Feature     # route/workflow tests, app/tests/feature
"vendor/bin/phpunit" --stderr --testsuite Unit        # Model/Module tests, app/tests/unit
"vendor/bin/phpunit" --stderr --filter testMethodName # single test
```

### Nix (devShell, packaging, NixOS module, VM tests)

```sh
nix develop          # PHP 8.3 + extensions, composer, node, mariadb, just, nix-output-monitor
just build-vm        # build the throwaway test VM (nixosConfigurations.test)
just boot-vm          # boot it in-terminal; http://127.0.0.1:8080
just clean            # tear down local VM artifacts
nix flake check       # evaluate all outputs; builds the package + boots both proxy-backend VM tests
nix flake check -L    # same, with full build/VM logs (slow -- boots two real VMs)
```

- `flake.nix` exposes `packages.hortusfox-web`, `overlays.default`, `nixosModules.default` (the `services.hortusfox-web` module, source at `nix/nixos-module/default.nix`), `devShells.default`, and `checks.<system>.{build,vm-test,vm-test-caddy}`.
- `package.nix` builds from this fork's own git-tracked source (`lib.fileset.gitTracked`), not a pinned upstream release.
- Full option reference and an example deployment live in `README.md`'s "NixOS" section — read that before changing `nix/nixos-module/default.nix`.
- Live production deploy config (for the user's own `vault` host) lives in a separate repo (`~/Code/NixOS/my-machines`), not in this one.

## Architecture

### Request flow (Asatru PHP framework, vendored in `vendor/danielbrendel/asatru-php-framework/src/`)

`app/config/routes.php` maps `[url, method, 'controller@method']` to `app/controller/<controller>.php` methods. Every controller extends `BaseController` (`app/controller/_base.php`), whose constructor runs on **every** request: auth-proxy handling, the login-wall redirect (an explicit allowlist of unauthenticated URLs — `/auth`, `/login`, password reset, and the `cronjob/*` endpoints), online-status update, language/theme loading. Add a new unauthenticated route (e.g. a token-based feed) by extending that allowlist or, like `api.php` does, giving the controller its own constructor-level auth (API token) instead of session auth.

Views (`app/views/*.php`) are plain PHP templates rendered via `view($this->layout, $yields, $attr)` (`BaseController::view()`); `layout/layout.php` holds the shared chrome, nav, and most Vue-modal markup. Frontend interactivity is a single Vue instance in `app/resources/js/app.js`, bundled by webpack into `public/js/app.js` — new modals/toggles are typically a new boolean flag on that Vue instance plus a block in `layout.php`, not a new JS file.

### Models (`app/models/*.php`)

Each extends `Asatru\Database\Model` (`vendor/.../src/database.php`). `static::raw($sql, $params)` is the primary query mechanism; `@THIS` in a SQL string is replaced with the calling model's class name (which is also the table name) — e.g. `static::raw('UPDATE @THIS SET ... WHERE id = ?', [...])`. There's no query builder/ORM relations layer beyond this.

**`DATETIME` vs `TIMESTAMP` column gotcha**: several models write `CURRENT_TIMESTAMP` as a literal SQL value into `DATETIME`-typed columns (e.g. `PlantsModel.last_edited_date`/`last_photo_date`). The PDO connection sets MySQL's session `time_zone` from `.env`'s `APP_TIMEZONE` *before* the Admin-configured display timezone (`AppModel.timezone`) is ever read (`vendor/.../src/database.php`); if those two ever disagree, every such write is permanently wrong (DATETIME has no timezone awareness and never self-corrects). `TIMESTAMP`-typed columns (e.g. `PlantLogModel.updated_at`) are immune — they auto-convert and always read back correctly regardless of session tz at write time. Prefer `TIMESTAMP` over `DATETIME` for any new column set via `CURRENT_TIMESTAMP`/`NOW()`.

### Modules (`app/modules/*.php`)

Stateless-ish helper/formatter classes (`WeatherModule`, `ICalModule`, `BackupModule`, `ThemeModule`, ...) called from controllers/models — the place for cross-cutting logic that doesn't belong on a single Model (e.g. `ICalModule::buildFeed()`/`buildTaskFeed()` format RFC 5545 `.ics` output consumed by `api.php`'s feed endpoints).

### Logging pattern

Plant/location edits write human-readable audit rows to `PlantLogModel`/`LocationLogModel` (`[System] <field> = <value>` style `content` strings) alongside the actual column update — these logs, being `TIMESTAMP`-typed, are a reliable ground truth for "what really happened when" if ever cross-checking suspect `DATETIME` data.

### Console commands (`php asatru <command>`)

Registered in `app/config/commands.php` (`[command, description, HandlerClass]`), handler classes in `app/commands/`. `php asatru` itself only runs migrations/console commands when `APP_DEBUG` is true (relevant for the NixOS module's `settings.APP_DEBUG`).

### Auth model

Session-based for the web app (`UserModel::getAuthUser()`); a separate workspace-wide bearer-style token (`ApiModel`, validated in `ApiController::__construct()`) for everything under `/api/...`, reused as-is by anything that needs unauthenticated-but-tokened access (REST API, the iCal subscription feeds).
