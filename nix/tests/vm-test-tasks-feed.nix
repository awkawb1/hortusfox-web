# Deployment-level regression check for the subscribable task-due-date
# iCal feed (GET /api/tasks/feed.ics, app/controller/api.php@tasks_feed):
# proves the feed is reachable with nothing but a workspace API token (no
# session cookie -- the "unauthenticated-but-tokened" auth model described
# in CLAUDE.md), rejects an invalid token, includes a task's plant
# reference line, and is gated off entirely when tasks_enable is off.
# Called once from flake.nix's `checks`.
{ pkgs, nixosModule }:

let
  # Known plaintext, embedded directly into the curl login POST below --
  # this is a throwaway test VM's password, not a real secret.
  adminPassword = "correct-horse-battery-staple";
  apiToken = "test-ical-token-0123456789";
in

pkgs.testers.nixosTest {
  name = "hortusfox-web-tasks-feed";

  nodes.machine = {
    imports = [ nixosModule ];

    services.hortusfox-web = {
      enable = true;
      proxy.ssl = false; # no internet/ACME inside the test VM
      settings.APP_DEBUG = true; # required for `php asatru migrate:*` to run
      adminAccount.passwordFile = pkgs.writeText "hortusfox-test-admin-password" adminPassword;
    };
  };

  testScript = ''
    machine.wait_for_unit("mysql.service")
    machine.wait_for_unit("hortusfox-setup.service")
    machine.wait_for_unit("phpfpm-hortusfox.service")
    machine.wait_for_unit("nginx.service")
    machine.wait_for_open_port(80)

    # Log in as the seeded admin -- creating the location/plant/task
    # fixtures below needs an authenticated session and a matching
    # csrf_token (the feed fetch itself, later, deliberately does not).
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

    # Fixtures: a location (plants can't be created without one), a plant
    # in it, and a workspace API token -- seeded directly via mariadb since
    # none of this is what the test is actually exercising (ApiModel's own
    # key-generation UI is a separate concern from the feed it gates).
    machine.succeed(
        "curl -sb /tmp/cookies -c /tmp/cookies -fL "
        f"--data-urlencode csrf_token={csrf_token} "
        "--data-urlencode name=Office "
        "http://localhost/admin/location/add"
    )
    location_id = machine.succeed(
        "mariadb -N hortusfox -e \"SELECT id FROM LocationsModel WHERE name='Office'\""
    ).strip()
    assert location_id, "Office location was not created"

    machine.succeed(
        "curl -sb /tmp/cookies -c /tmp/cookies -fL "
        f"--data-urlencode csrf_token={csrf_token} "
        "--data-urlencode name='Office Plant' "
        f"--data-urlencode location={location_id} "
        "http://localhost/plants/add"
    )
    plant_id = machine.succeed(
        "mariadb -N hortusfox -e \"SELECT id FROM PlantsModel WHERE name='Office Plant'\""
    ).strip()
    assert plant_id, "Office Plant was not created"

    machine.succeed(
        "mariadb hortusfox -e \"INSERT INTO ApiModel (token, active) VALUES ('${apiToken}', 1)\""
    )

    # Create a task with a due date, linked to the plant above -- this is
    # the actual fixture the feed renders.
    machine.succeed(
        "curl -sb /tmp/cookies -c /tmp/cookies -fL "
        f"--data-urlencode csrf_token={csrf_token} "
        "--data-urlencode title='Water the ficus' "
        "--data-urlencode description='Test task description' "
        "--data-urlencode due_date=2099-01-01 "
        f"--data-urlencode plant_id={plant_id} "
        "http://localhost/tasks/create"
    )
    task_id = machine.succeed(
        "mariadb -N hortusfox -e \"SELECT id FROM TasksModel WHERE title='Water the ficus'\""
    ).strip()
    assert task_id, "the task was not created"

    # The feed itself: fetched with no cookie jar at all, only the token
    # query param -- proving the "unauthenticated-but-tokened" auth model
    # actually holds for this route, not just that it works when a logged
    # -in session happens to also be present.
    headers = machine.succeed(
        "curl -s -D - -o /tmp/feed.ics http://localhost/api/tasks/feed.ics?token=${apiToken}"
    )
    assert "text/calendar" in headers, (
        f"tasks feed response is missing a text/calendar Content-Type:\n{headers}"
    )

    feed_body = machine.succeed("cat /tmp/feed.ics")
    assert "BEGIN:VCALENDAR" in feed_body, (
        f"tasks feed response is not a VCALENDAR document:\n{feed_body}"
    )
    assert "SUMMARY:Water the ficus" in feed_body, (
        f"tasks feed is missing the expected task SUMMARY:\n{feed_body}"
    )
    assert "Related plant: Office Plant" in feed_body, (
        f"tasks feed is missing the plant-reference description line:\n{feed_body}"
    )

    # An invalid token must be rejected, not silently ignored.
    bad_token_code = machine.succeed(
        "curl -s -o /dev/null -w '%{http_code}' "
        "http://localhost/api/tasks/feed.ics?token=not-a-real-token"
    ).strip()
    assert bad_token_code == "403", (
        f"tasks feed returned HTTP {bad_token_code} for an invalid token, expected 403"
    )

    # Flipping tasks_enable off must gate the feed off entirely, even with
    # a valid token (ApiController@tasks_feed's `if (!app('tasks_enable'))`
    # guard) -- a feature-disabled workspace shouldn't still leak task data
    # through a feed URL.
    machine.succeed("mariadb hortusfox -e 'UPDATE AppModel SET tasks_enable = 0'")
    disabled_code = machine.succeed(
        "curl -s -o /dev/null -w '%{http_code}' "
        "http://localhost/api/tasks/feed.ics?token=${apiToken}"
    ).strip()
    assert disabled_code == "403", (
        f"tasks feed returned HTTP {disabled_code} with tasks_enable=0, expected 403"
    )
  '';
}
