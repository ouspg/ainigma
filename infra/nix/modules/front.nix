{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ainigma.front;
  repoRoot = ../../..;

  # These invariants belong at the public edge so they cover proxied pages,
  # API responses, errors, and static assets alike. Hide upstream copies so a
  # browser never receives conflicting policies. HSTS intentionally applies
  # only to each configured host; do not add includeSubDomains until every
  # sibling hostname has a reviewed HTTPS-only contract.
  edgeSecurityHeaders = ''
    proxy_hide_header Strict-Transport-Security;
    proxy_hide_header X-Content-Type-Options;
    proxy_hide_header Referrer-Policy;
    proxy_hide_header Permissions-Policy;
    proxy_hide_header X-Frame-Options;
    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy "camera=(), geolocation=(), microphone=(), payment=(), usb=()" always;
    add_header X-Frame-Options "DENY" always;
  '';

  isWithin = prefix: path: path == prefix || lib.hasPrefix "${prefix}/" path;

  webSource = lib.cleanSourceWith {
    src = repoRoot;
    filter =
      path: _type:
      let
        absolutePath = toString path;
        rootPath = toString repoRoot;
        relativePath =
          if absolutePath == rootPath then "" else lib.removePrefix "${rootPath}/" absolutePath;
        pathComponents = lib.splitString "/" relativePath;
        containsNodeModules = builtins.elem "node_modules" pathComponents;
        excluded =
          containsNodeModules
          || isWithin "apps/web/dist" relativePath
          || isWithin "apps/web/.astro" relativePath
          || isWithin "target" relativePath
          || isWithin ".direnv" relativePath
          || lib.hasSuffix ".env" relativePath
          || lib.hasSuffix ".env.local" relativePath;
        allowed =
          relativePath == ""
          || relativePath == "package.json"
          || relativePath == "package-lock.json"
          || relativePath == "apps"
          || isWithin "apps/web" relativePath
          || relativePath == "courses"
          || isWithin "courses" relativePath
          || relativePath == "packages"
          || relativePath == "packages/design-tokens"
          || isWithin "packages/design-tokens" relativePath;

      in
      !excluded && allowed;
  };

  webApp = pkgs.buildNpmPackage {
    pname = "ainigma-web";
    version = "0.0.1";
    src = webSource;
    nodejs = pkgs.nodejs_24;
    npmDepsFetcherVersion = 2;
    # Recompute with NPM_FETCHER_VERSION=2 prefetch-npm-deps package-lock.json
    # when the repository dependency graph changes.
    npmDepsHash = "sha256-SqO9q+fUAGpdnFPdMCHcwQ029erkrKZsjxH8DuBIEt8=";
    npmBuildScript = "build:web";

    env = {
      NODE_ENV = "production";
      PUBLIC_AUTH_MODE = "github";
      PUBLIC_FEATURE_FINNISH = "false";
      PUBLIC_SUPABASE_URL = "https://${cfg.apiDomain}";
      PUBLIC_SUPABASE_PUBLISHABLE_KEY = cfg.publicSupabasePublishableKey;
    };

    installPhase = ''
      mkdir -p "$out"
      cp -R apps/web/dist/. "$out/"
    '';
  };
in
{
  options.ainigma.front = {
    enable = lib.mkEnableOption "the Ainigma front host";

    siteDomain = lib.mkOption {
      type = lib.types.str;
      default = "staging.ainigma.ouspg.org";
      description = "Hostname serving the Astro application.";
    };

    apiDomain = lib.mkOption {
      type = lib.types.str;
      default = "api.staging.ainigma.ouspg.org";
      description = "Hostname serving the Supabase API gateway.";
    };

    challengeDomain = lib.mkOption {
      type = lib.types.str;
      default = "challenge.staging.ainigma.ouspg.org";
      description = "DNS name used for the public learner TCP endpoint.";
    };

    acmeEmail = lib.mkOption {
      type = lib.types.str;
      description = "Email address used for the ACME account.";
    };

    publicSupabasePublishableKey = lib.mkOption {
      type = lib.types.str;
      description = ''
        The Supabase publishable key embedded in the public Astro bundle.
        This is intentionally public, but must be the key for the staging
        Supabase project before the image is deployed.
      '';
    };

    supabaseUpstream = lib.mkOption {
      type = lib.types.str;
      description = "Private data-host address and port for the Supabase API gateway.";
    };

    workerIngressUpstream = lib.mkOption {
      type = lib.types.str;
      description = "Private worker-ingress address and port for the TCP stream.";
    };

    stagingBasicAuthFile = lib.mkOption {
      type = lib.types.str;
      description = ''
        Runtime htpasswd file installed for Nginx without entering the Nix
        store. Every enabled front host must select its own SOPS secret path.
      '';
    };

    webPort = lib.mkOption {
      type = lib.types.port;
      default = 4323;
      description = "Loopback port used by the Astro Node server.";
    };

    challengePort = lib.mkOption {
      type = lib.types.port;
      default = 31337;
      description = "Public TCP port for the challenge ingress.";
    };

    challengeMaxConnectionsPerIp = lib.mkOption {
      type = lib.types.ints.positive;
      default = 64;
      description = "Outer Nginx connection limit per source IP for challenge TCP.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.acmeEmail != "";
        message = "ainigma.front.acmeEmail must not be empty";
      }
      {
        assertion = cfg.publicSupabasePublishableKey != "";
        message = "ainigma.front.publicSupabasePublishableKey must not be empty";
      }
      {
        assertion = cfg.supabaseUpstream != "";
        message = "ainigma.front.supabaseUpstream must not be empty";
      }
      {
        assertion = cfg.workerIngressUpstream != "";
        message = "ainigma.front.workerIngressUpstream must not be empty";
      }
    ];

    security.acme = {
      acceptTerms = true;
      defaults.email = cfg.acmeEmail;
    };

    systemd.services.ainigma-web = {
      description = "Ainigma Astro web application";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      environment = {
        HOST = "127.0.0.1";
        NODE_ENV = "production";
        PORT = toString cfg.webPort;
      };
      serviceConfig = {
        ExecStart = "${pkgs.nodejs_24}/bin/node ${webApp}/server/entry.mjs";
        WorkingDirectory = "/";
        Restart = "on-failure";
        RestartSec = "5s";
        DynamicUser = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        UMask = "0077";
      };
    };

    services.nginx = {
      enable = true;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;
      serverTokens = false;
      sslProtocols = "TLSv1.3";
      clientMaxBodySize = "5m";

      # Proxied sessions consume both a client and an upstream connection.
      appendConfig = ''
        worker_processes auto;
      '';
      eventsConfig = ''
        worker_connections 2048;
      '';

      appendHttpConfig = ''
        limit_req_zone $binary_remote_addr zone=ainigma_web_requests:10m rate=10r/s;
        limit_conn_zone $binary_remote_addr zone=ainigma_web_connections:10m;
        limit_req_zone $binary_remote_addr zone=ainigma_api_requests:10m rate=20r/s;
        limit_conn_zone $binary_remote_addr zone=ainigma_api_connections:10m;
      '';

      streamConfig = ''
        limit_conn_zone $binary_remote_addr zone=ainigma_challenge_connections:10m;

        upstream ainigma_worker_ingress {
          server ${cfg.workerIngressUpstream};
        }

        server {
          listen ${toString cfg.challengePort};
          limit_conn ainigma_challenge_connections ${toString cfg.challengeMaxConnectionsPerIp};
          proxy_connect_timeout 5s;
          proxy_timeout 1h;
          proxy_pass ainigma_worker_ingress;
        }
      '';

      virtualHosts = {
        "${cfg.siteDomain}" = {
          enableACME = true;
          forceSSL = true;
          extraConfig = ''
            auth_basic "Ainigma staging";
            auth_basic_user_file ${cfg.stagingBasicAuthFile};
            limit_req zone=ainigma_web_requests burst=20 nodelay;
            limit_conn ainigma_web_connections 256;
            limit_req_status 429;
            limit_conn_status 429;
            ${edgeSecurityHeaders}
          '';
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString cfg.webPort}";
            proxyWebsockets = true;
            recommendedProxySettings = true;
          };
          # Course assets are repository-owned downloads. Keep them out of
          # inline document contexts even if a browser ignores the download
          # attribute or receives a misleading upstream MIME type.
          locations."^~ /course-assets/" = {
            proxyPass = "http://127.0.0.1:${toString cfg.webPort}";
            recommendedProxySettings = true;
            extraConfig = ''
              # The Astro endpoint owns the download-specific policy. Keep
              # the edge-wide security headers here, but do not hide or
              # replace the endpoint's Content-Type, disposition, CSP, or
              # cache headers.
              ${edgeSecurityHeaders}
            '';
          };
        };

        "${cfg.apiDomain}" = {
          enableACME = true;
          # Do not redirect API requests: a client that incorrectly sends an
          # Authorization header over HTTP must not be forwarded elsewhere.
          # addSSL keeps the HTTP listener available for the ACME challenge;
          # the API location below rejects every other HTTP request.
          addSSL = true;
          extraConfig = ''
            limit_req zone=ainigma_api_requests burst=40 nodelay;
            limit_conn ainigma_api_connections 256;
            limit_req_status 429;
            limit_conn_status 429;
            ${edgeSecurityHeaders}
          '';
          locations."/" = {
            proxyPass = "http://${cfg.supabaseUpstream}";
            proxyWebsockets = true;
            recommendedProxySettings = true;
            extraConfig = ''
              default_type application/json;
              if ($scheme = http) {
                return 403 '{"error":"https_required","message":"Use HTTPS"}';
              }
              proxy_buffering off;
              proxy_read_timeout 1h;
              proxy_send_timeout 1h;
            '';
          };
        };
      };
    };

    # Basic Auth is restricted to the staging web vhost. The API and Realtime
    # endpoints use Supabase authentication and must remain usable by the app.
    systemd.services.nginx.unitConfig.ConditionPathExists = cfg.stagingBasicAuthFile;

    networking.firewall.allowedTCPPorts = [
      22
      80
      443
      cfg.challengePort
    ];
  };
}
