# Proves the reap timer is off until asked for, and that switching it on
# renders units that say what they mean: a sweep of the configured roots, with
# no --gone (a merge the forge cannot confirm is not a timer's call) and a
# catch-up for the days the machine was off.
{
  inputs,
  self,
  pkgs,
}:

let
  inherit (pkgs) lib;

  ciInputs = inputs // {
    dotless = self;
  };
  profile = import ./profile.nix;

  mkHome =
    extra:
    inputs.home-manager.lib.homeManagerConfiguration {
      inherit pkgs;

      extraSpecialArgs = {
        inputs = ciInputs;
        inherit profile;
      };

      modules = [
        self.homeModules.devstation
        (
          { lib, ... }:
          {
            home.username = "ci";
            home.homeDirectory = lib.mkForce "/build/ci";
            home.stateVersion = "24.05";

            sops.validateSopsFiles = false;
            sops.defaultSopsFile = lib.mkForce (builtins.toFile "ci-dummy-secrets.yaml" "{}\n");
          }
        )
        extra
      ];
    };

  off = mkHome { };
  on = mkHome {
    dotless.programs.git-wt.reap = {
      enable = true;
      onCalendar = "03:30";
      repoRoots = [
        "/build/ci/workspace"
        "/build/ci/src"
      ];
    };
  };

  service = on.config.systemd.user.services.git-wt-reap;
  timer = on.config.systemd.user.timers.git-wt-reap;
  # home-manager normalizes a unit value to a list of lines.
  start = lib.concatStringsSep " " (lib.toList service.Service.ExecStart);
in
assert lib.assertMsg (
  !(off.config.systemd.user.services ? git-wt-reap)
) "the reap timer is armed without being asked for";

assert lib.assertMsg (lib.hasInfix "reap --all" start) "the sweep is not reaping every repository";
assert lib.assertMsg (lib.hasInfix "--quiet" start) "the sweep reports every worktree it kept";
assert lib.assertMsg (
  !(lib.hasInfix "--gone" start)
) "the timer trusts a merge the forge cannot confirm";
assert lib.assertMsg (
  service.Service.Environment == [ "GIT_PR_REPO_ROOTS=/build/ci/workspace:/build/ci/src" ]
) "the configured roots did not reach the sweep";
assert lib.assertMsg (timer.Timer.OnCalendar == "03:30") "the schedule did not reach the timer";
assert lib.assertMsg timer.Timer.Persistent "a sweep missed while off is never caught up";

pkgs.runCommand "git-wt-reap-timer-test" { } "touch $out"
