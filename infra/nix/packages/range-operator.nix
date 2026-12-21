{
  pkgs,
  databasePort,
  gatewayListen,
  environmentFile,
  track,
}:
let
  python = pkgs.python3.withPackages (ps: [ ps.psycopg ]);
in
pkgs.writeShellScriptBin "ainigma-range-operator" ''
  set -eu
  if (( $# )); then
    echo 'Usage: sudo ainigma-range-operator' >&2
    exit 1
  fi
  ulimit -c 0
  exec 9<${pkgs.lib.escapeShellArg environmentFile}
  ${pkgs.util-linux}/bin/flock -n 9 || { echo 'Operator setup is already running' >&2; exit 1; }
  exec ${pkgs.coreutils}/bin/env -i \
    RANGE_CREDENTIALS=${../scripts/range-credentials.py} \
    SUPABASE_ENV=${pkgs.lib.escapeShellArg environmentFile} \
    RANGE_AUTH_GATEWAY=${pkgs.lib.escapeShellArg gatewayListen} \
    RANGE_DATABASE_PORT=${toString databasePort} \
    RANGE_OPERATOR_TRACK=${pkgs.lib.escapeShellArg track} \
    ${python}/bin/python3 -I ${../scripts/range-operator.py}
''
