{
  config,
  lib,
  ...
}:
let
  cfg = config.ainigma.front;
  local = cfg.mode == "local";
  tls = cfg.mode == "production";
  hostType = lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9.-]*";

  ingressUpstreamType = lib.types.submodule {
    options = {
      host = lib.mkOption {
        type = hostType;
        description = "DNS name or IPv4 address of a challenge ingress.";
      };
      port = lib.mkOption { type = lib.types.port; };
      backup = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
    };
  };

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
    ${lib.optionalString tls ''add_header Strict-Transport-Security "max-age=31536000" always;''}
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy "camera=(), geolocation=(), microphone=(), payment=(), usb=()" always;
    add_header X-Frame-Options "DENY" always;
  '';
  localProxyHeaders = lib.optionalString local ''
    proxy_set_header Host $http_host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-Host $http_host;
    proxy_set_header X-Forwarded-Server $hostname;
  '';
in
{
  options.ainigma.front = {
    enable = lib.mkEnableOption "the Ainigma front edge";
    mode = lib.mkOption {
      type = lib.types.enum [
        "production"
        "local"
      ];
      default = "production";
      description = "Deployment topology; production enables ACME, TLS, and HSTS.";
    };
    siteDomain = lib.mkOption {
      type = lib.types.str;
      default = "staging.ainigma.ouspg.org";
    };
    apiDomain = lib.mkOption {
      type = lib.types.str;
      default = "api.staging.ainigma.ouspg.org";
    };
    sitePort = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "Plain HTTP site port used only by the local topology.";
    };
    apiPort = lib.mkOption {
      type = lib.types.port;
      default = 8000;
      description = "Plain HTTP API port used only by the local topology.";
    };
    supabaseHost = lib.mkOption { type = lib.types.str; };
    supabasePort = lib.mkOption {
      type = lib.types.port;
      default = 8000;
    };
    basicAuthFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional runtime htpasswd path for the public site vhost.";
    };
    webPort = lib.mkOption {
      type = lib.types.port;
      default = 4323;
    };
    webHost = lib.mkOption {
      type = hostType;
      default = "127.0.0.1";
      description = "DNS name or IPv4 address of the Astro server.";
    };
    challengeIngressEnabled = lib.mkEnableOption "the public challenge TCP ingress";
    challengeIngressUpstreams = lib.mkOption {
      type = lib.types.listOf ingressUpstreamType;
      default = [ ];
    };
    challengePort = lib.mkOption {
      type = lib.types.port;
      default = 31337;
    };
    challengeMaxConnectionsPerIp = lib.mkOption {
      type = lib.types.ints.positive;
      default = 64;
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.challengeIngressEnabled || cfg.challengeIngressUpstreams != [ ];
        message = "ainigma.front.challengeIngressUpstreams must not be empty when ingress is enabled";
      }
    ];

    services.nginx = {
      enable = true;
      # Restart on a configuration change instead of reloading. A reload keeps
      # the running configuration when nginx rejects the new one (for example
      # after a limit_req_zone key change), which silently leaves the edge
      # without new listeners such as the challenge ingress.
      enableReload = false;
      # Compose-only upstream names exist only on its runtime network. The
      # container healthcheck validates that topology after DNS is available.
      validateConfigFile = tls;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = tls;
      serverTokens = false;
      sslProtocols = "TLSv1.3";
      clientMaxBodySize = "5m";
      logError = lib.mkIf local "stderr info";

      # Proxied sessions consume both a client and an upstream connection.
      appendConfig = ''
        worker_processes auto;
        worker_rlimit_nofile 16384;
      '';
      eventsConfig = ''
        worker_connections 4096;
      '';

      appendHttpConfig = ''
        # One page load can request many fingerprinted client assets at once.
        # Empty keys are not counted by limit_req, while pages and dynamic
        # endpoints retain the per-IP request limit.
        map $uri $ainigma_web_rate_key {
          default $binary_remote_addr;
          ~^/_astro/ "";
          /favicon.svg "";
        }
        limit_req_zone $ainigma_web_rate_key zone=ainigma_web_requests:10m rate=30r/s;
        limit_conn_zone $binary_remote_addr zone=ainigma_web_connections:10m;
        limit_req_zone $binary_remote_addr zone=ainigma_api_requests:10m rate=20r/s;
        limit_conn_zone $binary_remote_addr zone=ainigma_api_connections:10m;
        ${lib.optionalString local ''
          access_log /dev/stdout;
          proxy_temp_path /tmp/proxy_temp;
          client_body_temp_path /tmp/client_temp;
          fastcgi_temp_path /tmp/fastcgi_temp;
          uwsgi_temp_path /tmp/uwsgi_temp;
          scgi_temp_path /tmp/scgi_temp;
        ''}
      '';

      streamConfig = lib.optionalString cfg.challengeIngressEnabled ''
        limit_conn_zone $binary_remote_addr zone=ainigma_challenge_connections:10m;

        upstream ainigma_worker_ingress {
          ${lib.concatMapStrings (upstream: ''
            server ${upstream.host}:${toString upstream.port}${lib.optionalString upstream.backup " backup"};
          '') cfg.challengeIngressUpstreams}
        }

        server {
          listen ${toString cfg.challengePort};
          limit_conn ainigma_challenge_connections ${toString cfg.challengeMaxConnectionsPerIp};
          proxy_connect_timeout 5s;
          # The policy ceiling is two hours. Leave a small margin so the relay,
          # rather than the front proxy, records the authoritative close.
          proxy_timeout 2h5m;
          proxy_half_close on;
          proxy_next_upstream off;
          proxy_pass ainigma_worker_ingress;
        }
      '';

      virtualHosts = {
        ainigma-site = {
          serverName = cfg.siteDomain;
          listen = lib.optionals local [
            {
              addr = "0.0.0.0";
              port = cfg.sitePort;
            }
          ];
          enableACME = tls;
          forceSSL = tls;
          extraConfig = ''
            ${lib.optionalString (tls && cfg.basicAuthFile != null) ''
              auth_basic "Ainigma";
              auth_basic_user_file ${cfg.basicAuthFile};
            ''}
            # Limit page and dynamic requests without counting the public
            # assets excluded by ainigma_web_rate_key above.
            ${lib.optionalString (!local) ''
              limit_req zone=ainigma_web_requests burst=60 nodelay;
              limit_conn ainigma_web_connections 256;
              limit_req_status 429;
              limit_conn_status 429;
            ''}
            ${edgeSecurityHeaders}
          '';
          locations."/" = {
            proxyPass = "http://${cfg.webHost}:${toString cfg.webPort}";
            proxyWebsockets = true;
            recommendedProxySettings = !local;
            extraConfig = ''
              # Supabase SSR can emit several chunked Set-Cookie headers. Size
              # the response-header and companion buffers as one valid set.
              proxy_buffer_size 16k;
              proxy_buffers 8 16k;
              proxy_busy_buffers_size 24k;
              ${localProxyHeaders}
            '';
          };
          # Course assets are repository-owned downloads. Keep them out of
          # inline document contexts even if a browser ignores the download
          # attribute or receives a misleading upstream MIME type.
          # The location of the course-assets might change in the future!
          locations."^~ /course-assets/" = {
            proxyPass = "http://${cfg.webHost}:${toString cfg.webPort}";
            recommendedProxySettings = !local;
            extraConfig = ''
              # The Astro endpoint owns the download-specific policy. Keep
              # the edge-wide security headers here, but do not hide or
              # replace the endpoint's Content-Type, disposition, CSP, or
              # cache headers.
              ${edgeSecurityHeaders}
              ${localProxyHeaders}
            '';
          };
        };

        ainigma-api = {
          serverName = cfg.apiDomain;
          listen = lib.optionals local [
            {
              addr = "0.0.0.0";
              port = cfg.apiPort;
            }
          ];
          enableACME = tls;
          # Do not redirect API requests: a client that incorrectly sends an
          # Authorization header over HTTP must not be forwarded elsewhere.
          # addSSL keeps the HTTP listener available for the ACME challenge;
          # the API location below rejects every other HTTP request.
          addSSL = tls;
          extraConfig = ''
            limit_req zone=ainigma_api_requests burst=40 nodelay;
            limit_conn ainigma_api_connections 256;
            limit_req_status 429;
            limit_conn_status 429;
            ${edgeSecurityHeaders}
          '';
          locations."/" = {
            proxyPass = "http://${cfg.supabaseHost}:${toString cfg.supabasePort}";
            proxyWebsockets = true;
            recommendedProxySettings = true;
            extraConfig = ''
              default_type application/json;
              ${lib.optionalString tls ''
                if ($scheme = http) {
                  return 403 '{"error":"https_required","message":"Use HTTPS"}';
                }
              ''}
              proxy_buffering off;
              proxy_read_timeout 1h;
              proxy_send_timeout 1h;
            '';
          };
        };
      };
    };

    # Basic Auth is limited to the site vhost; API and Realtime endpoints use
    # Supabase authentication and must remain usable by the app.
    systemd.services.nginx.unitConfig = lib.optionalAttrs (cfg.basicAuthFile != null) {
      ConditionPathExists = cfg.basicAuthFile;
    };

    networking.firewall.allowedTCPPorts = [
      22
    ]
    ++ (
      if tls then
        [
          80
          443
        ]
      else
        [
          cfg.sitePort
          cfg.apiPort
        ]
    )
    ++ lib.optional cfg.challengeIngressEnabled cfg.challengePort;
  };
}
