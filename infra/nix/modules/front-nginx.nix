{ config, lib, ... }:
let
  cfg = config.ainigma.front;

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
in
{
  config = lib.mkIf cfg.enable {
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
        worker_rlimit_nofile 16384;
      '';
      eventsConfig = ''
        worker_connections 4096;
      '';

      appendHttpConfig = ''
        limit_req_zone $binary_remote_addr zone=ainigma_web_requests:10m rate=10r/s;
        limit_conn_zone $binary_remote_addr zone=ainigma_web_connections:10m;
        limit_req_zone $binary_remote_addr zone=ainigma_api_requests:10m rate=20r/s;
        limit_conn_zone $binary_remote_addr zone=ainigma_api_connections:10m;
      '';

      streamConfig = lib.optionalString cfg.challengeIngressEnabled ''
        limit_conn_zone $binary_remote_addr zone=ainigma_challenge_connections:10m;

        upstream ainigma_worker_ingress {
          server ${cfg.workerIngressUpstream};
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
          # The location of the course-assets might change in the future!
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
    ] ++ lib.optional cfg.challengeIngressEnabled cfg.challengePort;
  };
}
