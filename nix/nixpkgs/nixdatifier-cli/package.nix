{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  makeWrapper,
  installShellFiles,
  bash,
  nix-update-script,
  jq,
  git,
  curl,
  coreutils,
  util-linux,
  findutils,
  gnugrep,
  gnused,
  gawk,
  libnotify,
  direnv,
  fzf,
  chafa,
}:

let
  runtime = [
    bash
    jq
    git
    curl
    coreutils
    util-linux
    findutils
    gnugrep
    gnused
    gawk
    libnotify
    direnv
    fzf
    chafa
  ];
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "nixdatifier-cli";
  version = "2.1.2";

  src = fetchFromGitHub {
    owner = "Muddyblack";
    repo = "nixdatifier";
    tag = "v${finalAttrs.version}";
    hash = "sha256-l4c7/ZevA9ara3S3Nfrno7b4PlakX8+Mq5HxBhBfU7E=";
  };

  sourceRoot = "${finalAttrs.src.name}/package";

  nativeBuildInputs = [
    makeWrapper
    installShellFiles
  ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    dest="$out/share/nixdatifier/package"
    mkdir -p "$dest/contents" "$out/bin"
    cp metadata.json icon-emblem.png "$dest/"
    cp -r icons "$dest/"
    install -Dm644 icons/styles/classic.svg "$out/share/icons/hicolor/scalable/apps/nixdatifier.svg"
    cp -r contents/tools contents/code contents/icons "$dest/contents/"
    for shell in bash zsh fish; do
      ${lib.getExe bash} contents/tools/sh/nixdatifier completion $shell > nixdatifier.$shell
    done
    installShellCompletion --cmd nixdatifier \
      --bash nixdatifier.bash --zsh nixdatifier.zsh --fish nixdatifier.fish
    # Appended, so the nix and sudo already on the system always win.
    for helper in "$dest"/contents/tools/sh/*; do
      if [ -f "$helper" ] && [ -x "$helper" ]; then
        wrapProgram "$helper" --suffix PATH : ${lib.makeBinPath runtime}
      fi
    done
    ln -s "$dest/contents/tools/sh/nixdatifier" "$out/bin/nixdatifier"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/nixdatifier --version
    runHook postInstallCheck
  '';

  passthru.updateScript = nix-update-script { };

  meta = {
    description = "Command line and terminal view for NixOS generations, flake updates, cleanup and dev environments";
    homepage = "https://github.com/Muddyblack/nixdatifier";
    changelog = "https://github.com/Muddyblack/nixdatifier/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "nixdatifier";
    maintainers = [ ];
    # Both packages install bin/nixdatifier; lose the conflict to the window app.
    priority = 10;
  };
})
