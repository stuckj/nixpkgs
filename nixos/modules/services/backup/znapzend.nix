{
  config,
  lib,
  pkgs,
  ...
}:
let

  planDescription = ''
    The znapzend backup plan to use for the source.

    The plan specifies how often to backup and for how long to keep the
    backups. It consists of a series of retention periods to interval
    associations:

    ```
      retA=>intA,retB=>intB,...
    ```

    Both intervals and retention periods are expressed in standard units
    of time or multiples of them. You can use both the full name or a
    shortcut according to the following listing:

    ```
      second|sec|s, minute|min, hour|h, day|d, week|w, month|mon|m, year|y
    ```

    See {manpage}`znapzendzetup(1)` for more info.
  '';
  planExample = "1h=>10min,1d=>1h,1w=>1d,1m=>1w,1y=>1m";

  # A type for a string of the form number{b|k|M|G}
  mbufferSizeType = lib.types.str // {
    check = x: lib.types.str.check x && builtins.isList (builtins.match "^[0-9]+[bkMG]$" x);
    description = "string of the form number{b|k|M|G}";
  };

  enabledFeatures = lib.concatLists (
    lib.mapAttrsToList (name: enabled: lib.optional enabled name) cfg.features
  );

  # Type for a string that must contain certain other strings (the list parameter).
  # Note that these would need regex escaping.
  stringContainingStrings =
    list:
    let
      matching = s: map (str: builtins.match ".*${str}.*" s) list;
    in
    lib.types.str
    // {
      check = x: lib.types.str.check x && lib.all lib.isList (matching x);
      description = "string containing all of the characters ${lib.concatStringsSep ", " list}";
    };

  timestampType = stringContainingStrings [
    "%Y"
    "%m"
    "%d"
    "%H"
    "%M"
    "%S"
  ];

  destType =
    srcConfig:
    lib.types.submodule (
      { name, ... }:
      {
        options = {

          label = lib.mkOption {
            type = lib.types.str;
            description = "Label for this destination. Defaults to the attribute name.";
          };

          plan = lib.mkOption {
            type = lib.types.str;
            description = planDescription;
            example = planExample;
          };

          dataset = lib.mkOption {
            type = lib.types.str;
            description = "Dataset name to send snapshots to.";
            example = "tank/main";
          };

          host = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            description = ''
              Host to use for the destination dataset. Can be prefixed with
              `user@` to specify the ssh user.
            '';
            default = null;
            example = "john@example.com";
          };

          presend = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            description = ''
              Command to run before sending the snapshot to the destination.
              Intended to run a remote script via {command}`ssh` on the
              destination, e.g. to bring up a backup disk or server or to put a
              zpool online/offline. See also {option}`postsend`.
            '';
            default = null;
            example = "ssh root@bserv zpool import -Nf tank";
          };

          postsend = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            description = ''
              Command to run after sending the snapshot to the destination.
              Intended to run a remote script via {command}`ssh` on the
              destination, e.g. to bring up a backup disk or server or to put a
              zpool online/offline. See also {option}`presend`.
            '';
            default = null;
            example = "ssh root@bserv zpool export tank";
          };
        };

        config = {
          label = lib.mkDefault name;
          plan = lib.mkDefault srcConfig.plan;
        };
      }
    );

  srcType = lib.types.submodule (
    { name, config, ... }:
    {
      options = {

        enable = lib.mkOption {
          type = lib.types.bool;
          description = "Whether to enable this source.";
          default = true;
        };

        recursive = lib.mkOption {
          type = lib.types.bool;
          description = "Whether to do recursive snapshots.";
          default = false;
        };

        mbuffer = {
          enable = lib.mkOption {
            type = lib.types.bool;
            description = "Whether to use {command}`mbuffer`.";
            default = false;
          };

          port = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.u16;
            description = ''
              Port to use for {command}`mbuffer`.

              If this is null, it will run {command}`mbuffer` through
              ssh.

              If this is not null, it will run {command}`mbuffer`
              directly through TCP, which is not encrypted but faster. In that
              case the given port needs to be open on the destination host.
            '';
            default = null;
          };

          size = lib.mkOption {
            type = mbufferSizeType;
            description = ''
              The size for {command}`mbuffer`.
              Supports the units b, k, M, G.
            '';
            default = "1G";
            example = "128M";
          };

          command = lib.mkOption {
            # singleLineStr: this becomes a `key=value` line in the generated
            # backup-set file, so a newline would corrupt it.
            type = lib.types.singleLineStr;
            default = "mbuffer";
            example = "/run/current-system/sw/bin/mbuffer";
            description = ''
              The {command}`mbuffer` executable to use. By default the bare name
              `mbuffer` is used (resolved via `PATH`) so that the same value also
              works on non-NixOS or differently-versioned remote destinations.
              Override this to point at a specific path or wrapper.
            '';
          };

          params = lib.mkOption {
            # singleLineStr: written as a `mbuffer_param=...` line; a newline
            # would corrupt the generated backup-set file.
            type = lib.types.singleLineStr;
            default = "";
            example = "-R 10M";
            description = ''
              Extra arguments passed to every {command}`mbuffer` invocation, in
              addition to znapzend's built-in ones and the buffer size. For
              example, `-R 10M` rate-limits each stream to 10 MiB/s. Maps to the
              znapzend `mbuffer_param` backup-set property.

              Requires a znapzend version that supports the `mbuffer_param`
              property (see {option}`services.znapzend.maxConcurrentSends` for
              the version/packaging note).
            '';
          };

          # Source-side (local) mbuffer. The flat options above set the general
          # mbuffer that drives the destination(s) (and the source only in
          # port-to-port mode); this opt-in block enables a *local* mbuffer on
          # the sending host. It is the only way to get a buffer / hard rate cap
          # on the sender when the destination transits SSH (port = null), where
          # the general mbuffer never reaches the source. Writes the znapzend
          # src_mbuffer* properties.
          src = {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = ''
                Whether to run a {command}`mbuffer` stage locally on the sending
                host, ahead of the SSH / {command}`zfs send` pipe. Independent of
                the general {option}`services.znapzend.zetup.<name>.mbuffer.enable`
                above (which governs the destination). Enable this for a local
                buffer and/or a hard local send-rate cap (see
                {option}`services.znapzend.zetup.<name>.mbuffer.src.params`) over
                SSH transport, where the general mbuffer cannot reach the sender.
              '';
            };

            command = lib.mkOption {
              # singleLineStr: becomes a `src_mbuffer=...` line in the generated
              # backup-set file, so a newline would corrupt it.
              type = lib.types.singleLineStr;
              default = "mbuffer";
              example = "/run/current-system/sw/bin/mbuffer";
              description = ''
                The {command}`mbuffer` executable for the local source stage
                (a path or wrapper). Maps to the znapzend `src_mbuffer` property.
              '';
            };

            size = lib.mkOption {
              type = mbufferSizeType;
              default = "1G";
              example = "1G";
              description = ''
                Buffer size for the local source {command}`mbuffer`. Supports the
                units b, k, M, G. Maps to the znapzend `src_mbuffer_size` property.
              '';
            };

            params = lib.mkOption {
              # singleLineStr: written as a `src_mbuffer_param=...` line.
              type = lib.types.singleLineStr;
              default = "";
              example = "-R 75M";
              description = ''
                Extra arguments for the local source {command}`mbuffer`, e.g.
                `-R 75M` for a hard local send-rate cap of 75 MiB/s. Maps to the
                znapzend `src_mbuffer_param` property (which itself falls back to
                the general
                {option}`services.znapzend.zetup.<name>.mbuffer.params` when
                unset).

                The `src_mbuffer_param` property requires a znapzend version that
                supports it (see {option}`services.znapzend.maxConcurrentSends`
                for the version/packaging note); `src_mbuffer` and
                `src_mbuffer_size` work with any znapzend.
              '';
            };
          };
        };

        presnap = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          description = ''
            Command to run before snapshots are taken on the source dataset,
            e.g. for database locking/flushing. See also
            {option}`postsnap`.
          '';
          default = null;
          example = lib.literalExpression ''
            '''''${pkgs.mariadb}/bin/mysql -e "set autocommit=0;flush tables with read lock;\\! ''${pkgs.coreutils}/bin/sleep 600" &  ''${pkgs.coreutils}/bin/echo $! > /tmp/mariadblock.pid ; sleep 10'''
          '';
        };

        postsnap = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          description = ''
            Command to run after snapshots are taken on the source dataset,
            e.g. for database unlocking. See also {option}`presnap`.
          '';
          default = null;
          example = lib.literalExpression ''
            "''${pkgs.coreutils}/bin/kill `''${pkgs.coreutils}/bin/cat /tmp/mariadblock.pid`;''${pkgs.coreutils}/bin/rm /tmp/mariadblock.pid"
          '';
        };

        timestampFormat = lib.mkOption {
          type = timestampType;
          description = ''
            The timestamp format to use for constructing snapshot names.
            The syntax is `strftime`-like. The string must
            consist of the mandatory `%Y %m %d %H %M %S`.
            Optionally  `- _ . :`  characters as well as any
            alphanumeric character are allowed. If suffixed by a
            `Z`, times will be in UTC.
          '';
          default = "%Y-%m-%d-%H%M%S";
          example = "znapzend-%m.%d.%Y-%H%M%SZ";
        };

        sendDelay = lib.mkOption {
          type = lib.types.int;
          description = ''
            Specify delay (in seconds) before sending snaps to the destination.
            May be useful if you want to control sending time.
          '';
          default = 0;
          example = 60;
        };

        plan = lib.mkOption {
          type = lib.types.str;
          description = planDescription;
          example = planExample;
        };

        dataset = lib.mkOption {
          type = lib.types.str;
          description = "The dataset to use for this source.";
          example = "tank/home";
        };

        destinations = lib.mkOption {
          type = lib.types.attrsOf (destType config);
          description = "Additional destinations.";
          default = { };
          example = lib.literalExpression ''
            {
              local = {
                dataset = "btank/backup";
                presend = "zpool import -N btank";
                postsend = "zpool export btank";
              };
              remote = {
                host = "john@example.com";
                dataset = "tank/john";
              };
            };
          '';
        };
      };

      config = {
        dataset = lib.mkDefault name;
      };

    }
  );

  ### Generating the configuration from here

  cfg = config.services.znapzend;

  onOff = b: if b then "on" else "off";
  nullOff = b: if b == null then "off" else toString b;
  stripSlashes = lib.replaceStrings [ "/" ] [ "." ];

  attrsToFile =
    config: lib.concatStringsSep "\n" (builtins.attrValues (lib.mapAttrs (n: v: "${n}=${v}") config));

  mkDestAttrs =
    dst:
    with dst;
    lib.mapAttrs' (n: v: lib.nameValuePair "dst_${label}${n}" v) (
      {
        "" = lib.optionalString (host != null) "${host}:" + dataset;
        _plan = plan;
      }
      // lib.optionalAttrs (presend != null) {
        _precmd = presend;
      }
      // lib.optionalAttrs (postsend != null) {
        _pstcmd = postsend;
      }
    );

  mkSrcAttrs =
    srcCfg:
    with srcCfg;
    {
      enabled = onOff enable;
      # mbuffer.command defaults to the bare name (not a full path) to accommodate non-NixOS systems or differing mbuffer versions between source and target
      mbuffer =
        with mbuffer;
        if enable then command + lib.optionalString (port != null) ":${toString port}" else "off";
      mbuffer_size = mbuffer.size;
      post_znap_cmd = nullOff postsnap;
      pre_znap_cmd = nullOff presnap;
      recursive = onOff recursive;
      src = dataset;
      src_plan = plan;
      tsformat = timestampFormat;
      zend_delay = toString sendDelay;
    }
    // lib.optionalAttrs (mbuffer.enable && mbuffer.params != "") {
      mbuffer_param = mbuffer.params;
    }
    // lib.optionalAttrs mbuffer.src.enable (
      {
        src_mbuffer = mbuffer.src.command;
        src_mbuffer_size = mbuffer.src.size;
      }
      // lib.optionalAttrs (mbuffer.src.params != "") {
        src_mbuffer_param = mbuffer.src.params;
      }
    )
    // lib.foldr (a: b: a // b) { } (map mkDestAttrs (builtins.attrValues destinations));

  files = lib.mapAttrs' (
    n: srcCfg:
    let
      fileText = attrsToFile (mkSrcAttrs srcCfg);
    in
    {
      name = srcCfg.dataset;
      value = pkgs.writeText (stripSlashes srcCfg.dataset) fileText;
    }
  ) cfg.zetup;

in
{
  options = {
    services.znapzend = {
      enable = lib.mkEnableOption "ZnapZend ZFS backup daemon";

      logLevel = lib.mkOption {
        default = "debug";
        example = "warning";
        type = lib.types.enum [
          "debug"
          "info"
          "warning"
          "err"
          "alert"
        ];
        description = ''
          The log level when logging to file. Any of debug, info, warning, err,
          alert. Default in daemonized form is debug.
        '';
      };

      logTo = lib.mkOption {
        type = lib.types.str;
        default = "syslog::daemon";
        example = "/var/log/znapzend.log";
        description = ''
          Where to log to (syslog::\<facility\> or \<filepath\>).
        '';
      };

      mailErrorSummaryTo = lib.mkOption {
        type = lib.types.singleLineStr;
        default = "";
        description = ''
          Email address to send a summary to if "send task(s) failed".
        '';
      };

      noDestroy = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Does all changes to the filesystem except destroy.";
      };

      autoCreation = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Automatically create the destination dataset if it does not exist.";
      };

      # NOTE: this option and `mbuffer.params`/`mbuffer.command` require a
      # znapzend release that supports `--maxConcurrentSends` and the
      # `mbuffer_param` property. They are passed to znapzend only when set away
      # from their defaults, so existing configs are unaffected; but `pkgs.znapzend`
      # must be bumped to such a release before anyone enables them, or setting
      # `maxConcurrentSends > 0` will make the daemon fail to start (unknown CLI
      # option). Keep this module change paired with the package bump.
      maxConcurrentSends = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        example = 1;
        description = ''
          Limit the number of send/receive processes running at the same time
          across all backup sets. `0` (the default) means unlimited. Set to `1`
          to serialize sends (run them strictly one at a time), which dedicates
          bandwidth to each stream, avoids a single network hiccup failing all
          transfers at once, and reduces concurrent write load on the
          destination pool.

          Requires a znapzend version that supports the `--maxConcurrentSends`
          option; `pkgs.znapzend` must be new enough before this is set above 0.
        '';
      };

      zetup = lib.mkOption {
        type = lib.types.attrsOf srcType;
        description = "Znapzend configuration.";
        default = { };
        example = lib.literalExpression ''
          {
            "tank/home" = {
              # Make snapshots of tank/home every hour, keep those for 1 day,
              # keep every days snapshot for 1 month, etc.
              plan = "1d=>1h,1m=>1d,1y=>1m";
              recursive = true;
              # Send all those snapshots to john@example.com:rtank/john as well
              destinations.remote = {
                host = "john@example.com";
                dataset = "rtank/john";
              };
            };
          };
        '';
      };

      pure = lib.mkOption {
        type = lib.types.bool;
        description = ''
          Do not persist any stateful znapzend setups. If this option is
          enabled, your previously set znapzend setups will be cleared and only
          the ones defined with this module will be applied.
        '';
        default = false;
      };

      features.oracleMode = lib.mkEnableOption ''
        destroying snapshots one by one instead of using one long argument list.
        If source and destination are out of sync for a long time, you may have
        so many snapshots to destroy that the argument gets is too long and the
        command fails
      '';
      features.recvu = lib.mkEnableOption ''
        recvu feature which uses `-u` on the receiving end to keep the destination
        filesystem unmounted
      '';
      features.compressed = lib.mkEnableOption ''
        compressed feature which adds the options `-Lce` to
        the {command}`zfs send` command. When this is enabled, make
        sure that both the sending and receiving pool have the same relevant
        features enabled. Using `-c` will skip unnecessary
        decompress-compress stages, `-L` is for large block
        support and -e is for embedded data support. see
        {manpage}`znapzend(1)`
        and {manpage}`zfs(8)`
        for more info
      '';
      features.sendRaw = lib.mkEnableOption ''
        sendRaw feature which adds the options `-w` to the
        {command}`zfs send` command. For encrypted source datasets this
        instructs zfs not to decrypt before sending which results in a remote
        backup that can't be read without the encryption key/passphrase, useful
        when the remote isn't fully trusted or not physically secure. This
        option must be used consistently, raw incrementals cannot be based on
        non-raw snapshots and vice versa
      '';
      features.skipIntermediates = lib.mkEnableOption ''
        the skipIntermediates feature to send a single increment
        between latest common snapshot and the newly made one. It may skip
        several source snaps if the destination was offline for some time, and
        it should skip snapshots not managed by znapzend. Normally for online
        destinations, the new snapshot is sent as soon as it is created on the
        source, so there are no automatic increments to skip
      '';
      features.lowmemRecurse = lib.mkEnableOption ''
        use lowmemRecurse on systems where you have too many datasets, so a
        recursive listing of attributes to find backup plans exhausts the
        memory available to {command}`znapzend`: instead, go the slower
        way to first list all impacted dataset names, and then query their
        configs one by one
      '';
      features.zfsGetType = lib.mkEnableOption ''
        using zfsGetType if your {command}`zfs get` supports a
        `-t` argument for filtering by dataset type at all AND
        lists properties for snapshots by default when recursing, so that there
        is too much data to process while searching for backup plans.
        If these two conditions apply to your system, the time needed for a
        `--recursive` search for backup plans can literally
        differ by hundreds of times (depending on the amount of snapshots in
        that dataset tree... and a decent backup plan will ensure you have a lot
        of those), so you would benefit from requesting this feature
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.znapzend ];

    systemd.services = {
      znapzend = {
        description = "ZnapZend - ZFS Backup System";
        wantedBy = [ "zfs.target" ];
        after = [ "zfs.target" ];

        path = with pkgs; [
          config.boot.zfs.package
          mbuffer
          openssh
        ];

        preStart =
          lib.optionalString cfg.pure ''
            echo Resetting znapzend zetups
            ${pkgs.znapzend}/bin/znapzendzetup list \
              | grep -oP '(?<=\*\*\* backup plan: ).*(?= \*\*\*)' \
              | xargs -I{} ${pkgs.znapzend}/bin/znapzendzetup delete "{}"
          ''
          + lib.concatStringsSep "\n" (
            lib.mapAttrsToList (dataset: config: ''
              echo Importing znapzend zetup ${config} for dataset ${dataset}
              ${pkgs.znapzend}/bin/znapzendzetup import --write ${dataset} ${config} &
            '') files
          )
          + ''
            wait
          '';

        serviceConfig = {
          # znapzendzetup --import apparently tries to connect to the backup
          # host 3 times with a timeout of 30 seconds, leading to a startup
          # delay of >90s when the host is down, which is just above the default
          # service timeout of 90 seconds. Increase the timeout so it doesn't
          # make the service fail in that case.
          TimeoutStartSec = 180;
          # Needs to have write access to ZFS
          User = "root";
          ExecStart =
            let
              args = lib.concatStringsSep " " [
                "--logto=${cfg.logTo}"
                "--loglevel=${cfg.logLevel}"
                (lib.optionalString cfg.noDestroy "--nodestroy")
                (lib.optionalString cfg.autoCreation "--autoCreation")
                (lib.optionalString (
                  cfg.maxConcurrentSends > 0
                ) "--maxConcurrentSends=${toString cfg.maxConcurrentSends}")
                (lib.optionalString (cfg.mailErrorSummaryTo != "") "--mailErrorSummaryTo=${cfg.mailErrorSummaryTo}")
                (lib.optionalString (
                  enabledFeatures != [ ]
                ) "--features=${lib.concatStringsSep "," enabledFeatures}")
              ];
            in
            "${pkgs.znapzend}/bin/znapzend ${args}";
          ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
          Restart = "on-failure";
        };
      };
    };
  };

  meta.maintainers = with lib.maintainers; [ SlothOfAnarchy ];
}
