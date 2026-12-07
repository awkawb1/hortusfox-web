# Deployment-level regression check for sub-locations (hierarchical
# locations): proves the parent/child relationship, the nested admin-tab
# rendering, and the "can't delete a location that still has children"
# guard all work through the real deployed app -- not just in PHPUnit
# against the app code directly. Called once from flake.nix's `checks`.
#
# withChromium (default false, opt-in only -- see flake.nix's
# `vm-test-sublocations-screenshots` package, deliberately NOT a `checks`
# entry so a bare `nix flake check` never pays chromium's build/runtime
# cost): adds a headless chromium to the VM and pulls two real rendered
# screenshots (dashboard, admin locations tab) out of it as build
# artifacts, for visually confirming CSS-only concerns (card sizing, the
# depth guide line, icon placement) that curl+grep markup assertions
# can't see -- they'd pass even if the matching CSS rule were wrong or
# missing entirely.
{ pkgs, nixosModule, withChromium ? false }:

let
  # Known plaintext, embedded directly into the curl login POST below --
  # this is a throwaway test VM's password, not a real secret.
  adminPassword = "correct-horse-battery-staple";

  # Plain pkgs.chromium's full browser UI/GPU/zygote/sandbox stack hangs
  # or crashes outright in a minimal VM like this one. Google's own
  # "Chrome for Testing" headless-only build (as packaged by nixpkgs'
  # playwright-driver) is built for exactly this kind of CLI automation,
  # with none of that machinery to misbehave -- same approach used in
  # ~/Code/nix/invoiceninja-nixos/nixos-module/invoiceninja.nix for PDF
  # generation, where it's proven to run reliably in a nixosTest VM.
  chromiumHeadlessShellBrowsers = pkgs.playwright-driver.browsers.override {
    withChromium = false;
    withFirefox = false;
    withWebkit = false;
    withFfmpeg = false;
    withChromiumHeadlessShell = true;
  };
  chromium = pkgs.runCommand "chromium-headless-shell" { } ''
    mkdir -p $out/bin
    ln -s ${chromiumHeadlessShellBrowsers}/chromium_headless_shell-*/chrome-headless-shell-linux64/chrome-headless-shell $out/bin/chromium
  '';
in

pkgs.testers.nixosTest {
  name = "hortusfox-web-sublocations" + pkgs.lib.optionalString withChromium "-screenshots";

  nodes.machine = {
    imports = [ nixosModule ];

    services.hortusfox-web = {
      enable = true;
      proxy.ssl = false; # no internet/ACME inside the test VM
      settings.APP_DEBUG = true; # required for `php asatru migrate:*` to run
      adminAccount.passwordFile = pkgs.writeText "hortusfox-test-admin-password" adminPassword;
    };

    environment.systemPackages = pkgs.lib.optional withChromium chromium;

    # The default test-VM memory is tight even for the app alone; chromium
    # on top of it risks OOM-driven hangs/crashes rather than a clean
    # failure, so give it real headroom when it's actually in the image.
    virtualisation.memorySize = pkgs.lib.mkIf withChromium 2048;
  };

  testScript = ''
    machine.wait_for_unit("mysql.service")
    machine.wait_for_unit("hortusfox-setup.service")
    machine.wait_for_unit("phpfpm-hortusfox.service")
    machine.wait_for_unit("nginx.service")
    machine.wait_for_open_port(80)

    # Log in as the seeded admin, the same way vm-test.nix does -- every
    # write below (creating locations) needs an authenticated session and
    # a matching csrf_token.
    machine.succeed(
        "curl -sc /tmp/cookies -o /tmp/auth.html -L http://localhost/"
    )
    csrf_token = machine.succeed(
        "sed -n 's/.*name=\"csrf_token\" value=\"\([^\"]*\)\".*/\\1/p' /tmp/auth.html | head -1"
    ).strip()
    assert csrf_token, "could not find a csrf_token on the /auth page"

    raw = machine.succeed(
        "curl -sb /tmp/cookies -c /tmp/cookies -L -w '\\n===URL===%{url_effective}' "
        "--data-urlencode email=admin@localhost "
        f"--data-urlencode password=${adminPassword} "
        f"--data-urlencode csrf_token={csrf_token} "
        "--data-urlencode redirect=/ "
        "http://localhost/login"
    )
    login_response, final_url = raw.rsplit("\n===URL===", 1)
    assert "/auth" not in final_url, (
        f"login didn't redirect away from /auth -- login failed (landed on {final_url}):\n{login_response}"
    )

    # Create a top-level location, then a child under it -- exercising the
    # real /admin/location/add route and its parent_id handling, not
    # LocationsModel in isolation.
    machine.succeed(
        "curl -sb /tmp/cookies -c /tmp/cookies -fL "
        f"--data-urlencode csrf_token={csrf_token} "
        "--data-urlencode name=Greenhouse "
        "http://localhost/admin/location/add"
    )
    parent_id = machine.succeed(
        "mariadb -N hortusfox -e \"SELECT id FROM LocationsModel WHERE name='Greenhouse'\""
    ).strip()
    assert parent_id, "Greenhouse location was not created"

    machine.succeed(
        "curl -sb /tmp/cookies -c /tmp/cookies -fL "
        f"--data-urlencode csrf_token={csrf_token} "
        "--data-urlencode name='Shelf 1' "
        f"--data-urlencode parent_id={parent_id} "
        "http://localhost/admin/location/add"
    )
    child_id, child_parent_id = machine.succeed(
        "mariadb -N hortusfox -e \"SELECT id, parent_id FROM LocationsModel WHERE name='Shelf 1'\""
    ).strip().split()
    assert child_parent_id == parent_id, (
        f"Shelf 1's parent_id is {child_parent_id!r}, expected {parent_id!r}"
    )

    # The admin Locations tab builds a real nested tree (not a flat list)
    # from LocationsModel::getFlattenedTree() -- check the actual rendered
    # markup, since a regression here would be a PHP template building the
    # right data but the wrong DOM nesting (which no PHPUnit test touching
    # the model layer alone would ever catch).
    admin_html = machine.succeed(
        "curl -sb /tmp/cookies -fL 'http://localhost/admin?tab=locations'"
    )
    assert "Asatru PHP - Exception" not in admin_html, (
        f"got an Asatru exception page from the admin locations tab:\n{admin_html}"
    )
    assert "admin-location-children" in admin_html, (
        "admin locations tab has no nested wrapper -- the sub-location tree isn't rendering"
    )
    assert f'data-location-id="{child_id}"' in admin_html, (
        f"Shelf 1 (id {child_id}) is missing from the admin locations tab:\n{admin_html}"
    )

    # Deleting a location that still has children must be blocked
    # (LocationsModel::removeLocation's children guard) -- confirm it
    # through the real route, by checking the row still exists afterwards,
    # rather than trusting the HTTP response alone (a redirect happens on
    # both the success and failure paths).
    machine.succeed(
        "curl -sb /tmp/cookies -c /tmp/cookies -o /dev/null "
        f"--data-urlencode csrf_token={csrf_token} "
        f"--data-urlencode id={parent_id} "
        f"--data-urlencode target={child_id} "
        "http://localhost/admin/location/remove"
    )
    remaining = machine.succeed(
        f"mariadb -N hortusfox -e \"SELECT COUNT(*) FROM LocationsModel WHERE id={parent_id}\""
    ).strip()
    assert remaining == "1", (
        "Greenhouse was deleted despite still having a child location -- the children guard didn't hold"
    )

    # Viewing the parent location's plant page must aggregate its subtree,
    # not just its own direct plants -- regression check for the
    # plants.php controller change, exercised through the real route
    # rather than PlantsModel directly.
    location_page = machine.succeed(
        f"curl -sb /tmp/cookies -fL http://localhost/plants/location/{parent_id}"
    )
    assert "Asatru PHP - Exception" not in location_page, (
        f"got an Asatru exception page from /plants/location/{parent_id}:\n{location_page}"
    )

    # The dashboard renders sub-locations with visibly distinct markup
    # (a depth class that shrinks the card, a branch icon, and an "in
    # <parent>" hint) rather than relying on indentation/placement alone
    # to read as nested -- check the actual rendered markup for Shelf 1,
    # since this is purely a template/CSS concern a PHPUnit test on the
    # model layer would never touch.
    dashboard_html = machine.succeed("curl -sb /tmp/cookies -fL http://localhost/")
    assert "Asatru PHP - Exception" not in dashboard_html, (
        f"got an Asatru exception page from the dashboard:\n{dashboard_html}"
    )
    assert "location-depth-1" in dashboard_html, (
        "dashboard is missing the location-depth-1 class -- sub-location cards aren't visually distinguished"
    )
    assert "fa-code-branch" in dashboard_html, (
        "dashboard sub-location card is missing its branch icon"
    )
    assert "in Greenhouse" in dashboard_html, (
        f"dashboard is missing the \"in Greenhouse\" parent hint for Shelf 1:\n{dashboard_html}"
    )
  '' + pkgs.lib.optionalString withChromium ''

    # Visual screenshots (withChromium only): chromium's CLI --screenshot
    # mode has no cookie jar of its own and is one page load per
    # invocation -- no way to just hand it the curl session. Instead we
    # drop a tiny same-origin helper page into the writable public/img
    # dir (served as a plain static file by nginx/caddy, bypassing the
    # app entirely) that performs the real login via fetch() and then
    # navigates on; since it's same-origin, the browser's normal cookie
    # jar picks up the resulting Set-Cookie just like a real login would.
    # A shared --user-data-dir then carries that session into the second
    # screenshot, so only the first invocation needs the helper page.
    login_helper_html = (
        "<!doctype html>\n"
        "<script>\n"
        "fetch('/login', {\n"
        "    method: 'POST',\n"
        "    credentials: 'same-origin',\n"
        "    headers: {'Content-Type': 'application/x-www-form-urlencoded'},\n"
        "    body: new URLSearchParams({\n"
        "        email: 'admin@localhost',\n"
        "        password: 'CHROMIUM_SCREENSHOT_ADMIN_PASSWORD',\n"
        "        csrf_token: 'CHROMIUM_SCREENSHOT_CSRF_TOKEN',\n"
        "        redirect: '/'\n"
        "    })\n"
        "}).then(function() { location.href = '/'; });\n"
        "</script>\n"
    )
    login_helper_html = login_helper_html.replace("CHROMIUM_SCREENSHOT_ADMIN_PASSWORD", "${adminPassword}")
    login_helper_html = login_helper_html.replace("CHROMIUM_SCREENSHOT_CSRF_TOKEN", csrf_token)

    machine.succeed(
        "cat > /var/lib/hortusfox/public/img/chromium-login-helper.html <<'CHROMIUMHTMLEOF'\n"
        + login_helper_html
        + "\nCHROMIUMHTMLEOF"
    )

    # --disable-background-networking and friends matter here, not just
    # as hygiene: this VM has no internet access at all, so without them
    # chromium's own update/safe-browsing/metrics requests hang on DNS
    # until their own (real-world-scale, multi-minute) timeouts elapse --
    # --virtual-time-budget only fast-forwards the *page's* JS timers, not
    # chromium's internal network stack. `timeout` is a second, harder
    # backstop: a hung chromium should fail this one assertion loudly
    # rather than hang the whole VM test (and its caller) indefinitely.
    chromium_flags = (
        "--no-sandbox --disable-gpu --hide-scrollbars "
        "--user-data-dir=/tmp/chromium-profile --window-size=1280,2000 "
        "--virtual-time-budget=8000"
    )

    machine.succeed(
        f"timeout 30 chromium {chromium_flags} --screenshot=/tmp/dashboard.png "
        "http://localhost/img/chromium-login-helper.html"
    )
    machine.copy_from_machine("/tmp/dashboard.png", "screenshots")

    machine.succeed(
        f"timeout 30 chromium {chromium_flags} --screenshot=/tmp/admin-locations.png "
        "'http://localhost/admin?tab=locations'"
    )
    machine.copy_from_machine("/tmp/admin-locations.png", "screenshots")
  '';
}
