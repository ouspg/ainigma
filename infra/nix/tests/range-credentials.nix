{ pkgs }:
pkgs.runCommand "range-credentials-check"
  {
    nativeBuildInputs = [
      pkgs.postgresql_17
      pkgs.openssl
      (pkgs.python3.withPackages (ps: [ ps.psycopg ]))
    ];
  }
  ''
    umask 077
    export CREDENTIALS_DIRECTORY="$PWD" RUNTIME_DIRECTORY="$PWD/service-files"
    export PGHOST="$PWD" PGDATABASE=postgres
    export PGPORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
    export RANGE_DATABASE_PORT="$PGPORT"
    mkdir "$RUNTIME_DIRECTORY"
    initdb -D pg --no-sync --auth-local=peer --auth-host=scram-sha-256 -E UTF8 --locale=C >/dev/null
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
      -addext 'subjectAltName=DNS:localhost' -keyout pg/server.key -out pg/server.crt >/dev/null 2>&1
    pg_ctl -D pg -o "-h 127.0.0.1 -k $PWD -p $PGPORT -c ssl=on -c shared_buffers=12MB" -w -t 10 -l pg.log start
    trap 'pg_ctl -D pg -m fast -w -t 10 stop' EXIT
    timeout 60s python3 ${./range-credentials.py} ${../scripts/range-credentials.py}
    touch "$out"
  ''
