{ pkgs }:
pkgs.runCommand "range-credentials-check"
  {
    nativeBuildInputs = [
      pkgs.openssl
      (pkgs.python3.withPackages (ps: [ ps.psycopg ]))
    ];
  }
  ''
    python3 -I ${./range-credentials.py} ${../scripts/range-credentials.py}

    bash ${../scripts/range-gateway-tls.sh} "$PWD" 2
    test ! -e gateway-ca-key.pem
    test "$(stat -c %a gateway-key.pem)" = 600
    openssl verify -purpose sslserver -verify_hostname probe.targets.test \
      -CAfile gateway-ca.pem gateway-chain.pem
    if openssl verify -verify_hostname example.org -CAfile gateway-ca.pem gateway-chain.pem; then
      exit 1
    fi
    touch "$out"
  ''
