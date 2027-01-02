# camera-streamer: the streamer crowsnest starts for `mode: camera-streamer`.
# It is the one that offers WebRTC, which the configurator's VAOC view uses
# (/webcam/webrtc). Not in nixpkgs.
{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  pkg-config,
  unixtools,
  openssl,
  ffmpeg,
  libcamera,
}:

stdenv.mkDerivation {
  pname = "camera-streamer";
  version = "0.4.2-unstable-2026-12-10";

  src = fetchFromGitHub {
    owner = "ayufan";
    repo = "camera-streamer";
    rev = "8197006d0420239be6403682a25aca08b0ab0332";
    # libdatachannel (WebRTC) and its own dependencies are git submodules.
    fetchSubmodules = true;
    hash = "sha256-Y4OLGlnrW+lrt7xcQocsu7I6iFAI7aLT/2uaT4V7i0w=";
  };

  nativeBuildInputs = [
    cmake # for libdatachannel, which the Makefile builds in place
    pkg-config
    unixtools.xxd
  ];
  dontUseCmakeConfigure = true;

  buildInputs = [
    openssl
    ffmpeg
    libcamera
  ];

  postPatch = ''
    # The submodules are already in the source; there is no git checkout here.
    sed -i '/git submodule update/d' Makefile
    # Warnings of a newer compiler than the author's must not stop the build.
    sed -i 's/^CFLAGS := -Werror /CFLAGS := /' Makefile
  '';

  makeFlags = [
    "GIT_VERSION=v0.4.2"
    "GIT_REVISION=8197006"
    "CCACHE="
    "USE_RTSP=0" # live555 is not used by RatOS (enable_rtsp: false)
  ];
  enableParallelBuilding = true;

  installPhase = ''
    runHook preInstall
    install -D -m 0755 camera-streamer $out/bin/camera-streamer
    runHook postInstall
  '';

  meta = {
    description = "Camera streamer with MJPEG, H264 and WebRTC output, using hardware encoding on a Raspberry Pi";
    homepage = "https://github.com/ayufan/camera-streamer";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "camera-streamer";
  };
}
