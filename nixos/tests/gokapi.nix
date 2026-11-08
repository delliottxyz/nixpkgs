{ lib, ... }:
let
  port = 53842;
  url = "http://127.0.0.1:${toString port}";
in
{
  name = "gokapi";

  meta.maintainers = with lib.maintainers; [ delliott ];

  nodes.machine = {
    services.gokapi = {
      enable = true;
      mutableSettings = true;
      settings.ServerUrl = "${url}/";
      settingsFile = "/run/gokapi-settings.json";
    };
    systemd.tmpfiles.settings.gokapi = {
      "/run/gokapi-password".f.argument = "first-password";
      "/run/gokapi-settings.json".f.argument = ''{"PublicName":"From settingsFile"}'';
    };

    specialisation.declarative.configuration.services.gokapi = {
      mutableSettings = lib.mkForce false;
      initialPasswordFile = "/run/gokapi-password";
    };
  };

  testScript = ''
    config = "/var/lib/gokapi/config/config.json"

    def login(password):
        token = machine.succeed(
            "curl -sf ${url}/login | sed -n 's/.*name=\"csrf-token\" value=\"\\([^\"]*\\)\".*/\\1/p'"
        ).strip()
        return "URL=./admin" in machine.succeed(
            f"curl -sf ${url}/login -d username=admin -d password={password} -d csrf-token={token}"
        )

    def restart():
        machine.systemctl("restart gokapi.service")
        machine.wait_for_open_port(${toString port})

    def switch(system):
        machine.succeed(f"{system}/bin/switch-to-configuration test")
        machine.wait_for_open_port(${toString port})

    def file_salt():
        return machine.succeed(f"grep -o '\"SaltFiles\": \"[^\"]*\"' {config}")

    def passwords_applied():
        return int(machine.succeed("journalctl -u gokapi.service | grep -c 'New password has been set' || true"))

    with subtest("a new mutable install is left to the setup wizard"):
        machine.wait_for_open_port(${toString port})
        machine.succeed("curl -sf ${url}/setup/start | grep 'Gokapi Setup'")
        machine.fail(f"test -e {config}")

    with subtest("a new declarative install sets the password and merges settingsFile"):
        switch("/run/booted-system/specialisation/declarative")
        assert login("first-password")
        machine.succeed("curl -sf ${url}/login | grep 'From settingsFile'")

    with subtest("the file salt and password are kept across restarts"):
        salt = file_salt()
        restart()
        assert file_salt() == salt
        assert passwords_applied() == 1

    with subtest("a changed initialPasswordFile is not applied to an existing config"):
        machine.succeed("echo second-password > /run/gokapi-password")
        restart()
        assert login("first-password")
        assert passwords_applied() == 1

    with subtest("mutable mode keeps changes made outside Nix and merges settingsFile"):
        switch("/run/booted-system")
        machine.succeed(f"sed -i 's/\"MaxFileSizeMB\": [0-9]*/\"MaxFileSizeMB\": 1234/' {config}")
        machine.succeed("echo '{\"PublicName\":\"Changed settingsFile\"}' > /run/gokapi-settings.json")
        restart()
        machine.succeed(f"grep '\"MaxFileSizeMB\": 1234' {config}")
        machine.succeed("curl -sf ${url}/login | grep 'Changed settingsFile'")
        assert login("first-password")
        assert file_salt() == salt

    with subtest("switching back to declarative resets settings but keeps the file salt"):
        switch("/run/booted-system/specialisation/declarative")
        machine.succeed(f"grep '\"MaxFileSizeMB\": 102400' {config}")
        assert login("first-password")
        assert file_salt() == salt

    with subtest("deleting the config file applies initialPasswordFile again"):
        machine.succeed(f"rm {config}")
        restart()
        assert login("second-password")
        assert passwords_applied() == 2

    with subtest("a corrupt config file stops the service with a clear error"):
        machine.succeed(f"echo '{{' > {config}")
        machine.fail("systemctl restart gokapi.service")
        machine.succeed("journalctl -u gokapi.service | grep 'is empty or not a JSON object'")
  '';
}
