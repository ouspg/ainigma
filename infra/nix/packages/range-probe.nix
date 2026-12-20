{ pkgs, databasePort }:
let
  python = pkgs.python3.withPackages (ps: [ ps.psycopg ]);
in
# Fixed command suitable for a restricted SSH key on a separate database host.
pkgs.writeShellScriptBin "ainigma-range-probe" ''
  exec ${pkgs.coreutils}/bin/env -i \
    CREDENTIALS_DIRECTORY=/run/ainigma-range-bootstrap \
    RANGE_DATABASE_PORT=${toString databasePort} \
    RANGE_IDLE_SQL=${../scripts/range-idle.sql} \
    RANGE_HEALTH_SQL=${../scripts/range-health.sql} \
    RANGE_CATALOG_SQL=${../scripts/range-catalog.sql} \
    ${pkgs.coreutils}/bin/timeout 20 ${python}/bin/python3 -I ${../scripts/range-credentials.py} probe
''
