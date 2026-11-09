#!/usr/bin/env bash

# The CA bundle the containers trust, both while their image is built and at
# run time, so HTTPS works behind a TLS-inspecting corporate proxy (e.g.
# Zscaler). SECURE_AI_CA_BUNDLE, when set, names a PEM bundle to use instead
# of the host's trust store; it replaces the container's own store, so it must
# be complete (e.g. the system bundle with the corporate root appended).

# Secret id under which `docker build` receives the bundle; the Dockerfiles
# mount it at /run/secrets/<id>.
CA_BUNDLE_BUILD_SECRET_ID="ca-bundle"

# Sets CA_BUNDLE_FILE to the bundle to trust, or to "" (with a warning) when
# the host has none. The macOS keychain export is written into directory $1.
# Returns 1 if SECURE_AI_CA_BUNDLE is set but is not a non-empty file.
resolve_ca_bundle() {
  local export_dir="$1" candidate
  CA_BUNDLE_FILE=""
  if [ -n "${SECURE_AI_CA_BUNDLE:-}" ]; then
    if [ ! -f "$SECURE_AI_CA_BUNDLE" ] || [ ! -s "$SECURE_AI_CA_BUNDLE" ]; then
      log_error "SECURE_AI_CA_BUNDLE is set to '$SECURE_AI_CA_BUNDLE', which is not a non-empty file."
      return 1
    fi
    CA_BUNDLE_FILE="$SECURE_AI_CA_BUNDLE"
    return 0
  fi
  case "$(uname -s)" in
    Darwin)
      candidate="$export_dir/ca-certificates.crt"
      if { security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain
           security find-certificate -a -p /Library/Keychains/System.keychain; } >"$candidate" 2>/dev/null \
         && [ -s "$candidate" ]; then
        CA_BUNDLE_FILE="$candidate"
      else
        rm -f "$candidate"
        log_warn "could not export CA certificates from the macOS keychain; HTTPS requests inside the container may fail"
      fi
      ;;
    *)
      for candidate in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem; do
        if [ -s "$candidate" ]; then
          CA_BUNDLE_FILE="$candidate"
          return 0
        fi
      done
      log_warn "no host CA bundle found; HTTPS requests inside the container may fail"
      ;;
  esac
}

# Runs `docker build "$@"` quietly (see run_quietly), handing it the CA bundle
# as a build secret when there is one. A secret rather than a build arg or a
# COPY keeps the bundle out of the image and its history.
docker_build_trusting_ca_bundle() {
  local export_dir status=0
  local -a secret_args=()
  export_dir="$(mktemp -d)"
  if ! resolve_ca_bundle "$export_dir"; then
    rm -rf "$export_dir"
    return 1
  fi
  if [ -n "$CA_BUNDLE_FILE" ]; then
    secret_args=(--secret "id=$CA_BUNDLE_BUILD_SECRET_ID,src=$CA_BUNDLE_FILE")
  fi
  # ${arr[@]+...}: bash 3.2 treats expanding an empty array under set -u as unbound.
  run_quietly docker build ${secret_args[@]+"${secret_args[@]}"} "$@" || status=$?
  rm -rf "$export_dir"
  return "$status"
}
