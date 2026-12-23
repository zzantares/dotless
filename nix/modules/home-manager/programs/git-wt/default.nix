{
  config,
  pkgs,
  lib,
  ...
}:

# A timer for `git wt reap', which finishes the worktrees whose branches have
# merged. Off by default: the command removes directories, and a library does
# not arm that for a consumer who has not asked.

let
  cfg = config.dotless.programs.git-wt.reap;
in
{
  options.dotless.programs.git-wt.reap = {
    enable = lib.mkEnableOption "a timer that finishes merged worktrees";

    onCalendar = lib.mkOption {
      type = lib.types.str;
      default = "daily";
      description = ''
        When to sweep, in systemd.time(7) calendar format.
      '';
    };

    repoRoots = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "${config.home.homeDirectory}/workspace" ];
      description = ''
        Directories to search for repositories, as `git pr` searches them.
      '';
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    systemd.user.services.git-wt-reap = {
      Unit = {
        Description = "Finish the worktrees whose branches have merged";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
      };

      Service = {
        Type = "oneshot";
        # --quiet, because the journal wants what changed, not a line per
        # worktree that was left alone. No --gone: a merge the forge cannot
        # confirm is for a person to decide about, not a timer.
        ExecStart = "${pkgs.pr-tools}/bin/git-wt reap --all --quiet";
        Environment = [ "GIT_PR_REPO_ROOTS=${lib.concatStringsSep ":" cfg.repoRoots}" ];
        # A sweep that cannot finish is a sweep that found the forge down, and
        # the next one is a day away. Bounded so it cannot sit on a hung fetch.
        TimeoutStartSec = "10m";
      };
    };

    systemd.user.timers.git-wt-reap = {
      Unit.Description = "Sweep merged worktrees";
      Timer = {
        OnCalendar = cfg.onCalendar;
        # The machine is not always up at the hour this names, and a sweep
        # missed is a sweep worth catching up on.
        Persistent = true;
        # Away from the hour itself: nothing here is urgent, and a boot has
        # better things to do than fetch every repository.
        RandomizedDelaySec = "30m";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
