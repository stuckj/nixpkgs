{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchurl,
  perl,
  autoreconfHook,
}:

let
  # when upgrade znapzend, check versions of Perl libs here: https://github.com/oetiker/znapzend/blob/master/cpanfile
  # pinned versions are listed at https://github.com/oetiker/znapzend/blob/v0.23.1/thirdparty/cpanfile-5.38.snapshot

  MojoLogClearable = perl.pkgs.buildPerlModule rec {
    pname = "Mojo-Log-Clearable";
    version = "1.001";
    src = fetchurl {
      url = "mirror://cpan/authors/id/D/DB/DBOOK/Mojo-Log-Clearable-${version}.tar.gz";
      hash = "sha256-guBqKdWemc4mC/xp77Wd7qeV2iRqY4wrQ5NRsHtsCnI=";
    };
    buildInputs = with perl.pkgs; [ ModuleBuildTiny ];
    propagatedBuildInputs = with perl.pkgs; [
      Mojolicious
      RoleTiny
      ClassMethodModifiers
    ];
  };

  perl' = perl.withPackages (
    p: with p; [
      ClassMethodModifiers
      ExtUtilsConfig
      ExtUtilsHelpers
      ExtUtilsInstallPaths
      ModuleBuildTiny
      MojoLogClearable
      Mojolicious
      RoleTiny
    ]
  );
in
stdenv.mkDerivation (finalAttrs: {
  pname = "znapzend";
  # PLACEHOLDER BUMP — finalize before opening the nixpkgs PR.
  # The znapzend NixOS module in this change adds options (maxConcurrentSends,
  # mbuffer.params, mbuffer.src.params) that need znapzend features merged
  # upstream in #706/#707/#708 but NOT yet in any tagged release — the newest
  # tag v0.23.6 predates them. Before opening the PR:
  #   1. set `version` to the first release that includes those merges
  #      (0.23.7 or whatever oetiker tags next), and
  #   2. replace `hash = lib.fakeHash` with the real source hash: run
  #      `nix-build -A znapzend` once — the fake hash makes it fail and print
  #      the correct `sha256-…`, which you paste in below.
  # See the matching NOTE in nixos/modules/services/backup/znapzend.nix.
  version = "0.23.6"; # TODO: bump to the release containing #707/#708

  src = fetchFromGitHub {
    owner = "oetiker";
    repo = "znapzend";
    # Sometimes there's a branch with the same name as the tag,
    # confusing fetchFromGitHub. Working around this by prefixing
    # with `refs/tags/`.
    tag = "v${finalAttrs.version}";
    hash = lib.fakeHash; # TODO: real hash for the bumped tag (see note above)
  };

  outputs = [
    "out"
    "man"
  ];

  buildInputs = [ perl' ];
  nativeBuildInputs = [ autoreconfHook ];

  postPatch = ''
    sed -i 's/^SUBDIRS =.*$/SUBDIRS = lib/' Makefile.am
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    $out/bin/znapzend --version
  '';

  meta = {
    description = "High performance open source ZFS backup with mbuffer and ssh support";
    homepage = "https://www.znapzend.org";
    license = lib.licenses.gpl3;
    maintainers = with lib.maintainers; [
      otwieracz
      ma27
    ];
    platforms = lib.platforms.all;
  };
})
