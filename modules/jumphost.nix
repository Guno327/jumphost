# Nebula lighthouse + public entry point: HAProxy (443/80/853), Traefik (game ports),
# dnsdist (DNS over Nebula, DoT fallback), Caddy ("backend down" page), all forwarding
# to the main backend over Nebula.
{ config, lib, pkgs, hostName, ... }:
let
  backend = "100.100.0.3";
  tcpPorts = [ 8888 7777 636 25565 ];
  udpPorts = [ 8211 7777 2456 2457 25565 ];

  certName = "ghov.net";
  certDir = config.security.acme.certs.${certName}.directory;

  str = toString;
  forPorts = ports: f: lib.listToAttrs (map f ports);

  dnsdistConf = pkgs.writeText "dnsdist.conf" ''
    setLocal("0.0.0.0:53")
    addTLSLocal("127.0.0.1:8853", "${certDir}/fullchain.pem", "${certDir}/key.pem")

    setACL({"127.0.0.1/8", "100.100.0.0/16", "10.0.0.0/24"})
    setSecurityPollSuffix("")

    newServer({address="${backend}:53", name="blocky", order=1, checkInterval=2, maxCheckFailures=2})
    newServer({address="9.9.9.9:53", name="quad9", order=2})

    setServerPolicy(firstAvailable)
  '';
in
{
  networking.hostName = hostName;
  time.timeZone = "UTC";
  system.stateVersion = "26.11";

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    trusted-users = [ "root" ];
  };
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };
  nix.optimise.automatic = true;

  environment.systemPackages = with pkgs; [ curl dig htop tcpdump ];

  # ---------- access ----------
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };
  # root is used only by CI (nixos-anywhere, deploy-rs)
  users.users.root.openssh.authorizedKeys.keyFiles = [ ../keys/deploy.pub ];

  programs.fish.enable = true;
  users.users.gunnar = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    shell = pkgs.fish;
    openssh.authorizedKeys.keyFiles = [ ../keys/gunnar.pub ];
  };
  security.sudo.wheelNeedsPassword = false;

  # ---------- firewall ----------
  networking.firewall = {
    enable = true;
    allowedTCPPorts = [ 22 80 443 853 ] ++ tcpPorts;
    allowedUDPPorts = [ 4242 ] ++ udpPorts;
    # DNS :53 is only served over Nebula
    trustedInterfaces = [ "nebula0" ];
  };

  # ---------- secrets ----------
  # The shared jumphost age key is placed here by the provision workflow.
  sops = {
    defaultSopsFile = ../secrets/common.yaml;
    age.keyFile = "/var/lib/sops-nix/key.txt";
    age.sshKeyPaths = [ ];
    gnupg.sshKeyPaths = [ ];

    secrets.cloudflare_token = { };
    secrets.nebula_crt = {
      sopsFile = ../secrets + "/${hostName}.yaml";
      owner = "nebula-mesh";
      restartUnits = [ "nebula@mesh.service" ];
    };
    secrets.nebula_key = {
      sopsFile = ../secrets + "/${hostName}.yaml";
      owner = "nebula-mesh";
      restartUnits = [ "nebula@mesh.service" ];
    };

    templates."acme-cloudflare.env".content = ''
      CF_DNS_API_TOKEN=${config.sops.placeholder.cloudflare_token}
      CF_ZONE_API_TOKEN=${config.sops.placeholder.cloudflare_token}
    '';
  };

  # ---------- Nebula (lighthouse) ----------
  services.nebula.networks.mesh = {
    enable = true;
    isLighthouse = true;
    ca = "${../files/nebula-ca.crt}";
    cert = config.sops.secrets.nebula_crt.path;
    key = config.sops.secrets.nebula_key.path;
    listen = {
      host = "0.0.0.0";
      port = 4242;
    };
    tun.device = "nebula0";
    firewall = {
      outbound = [{ host = "any"; port = "any"; proto = "any"; }];
      inbound = [{ host = "any"; port = "any"; proto = "any"; }];
    };
    settings = {
      punchy.punch = true;
      relay = {
        am_relay = false;
        use_relays = true;
      };
    };
  };

  # ---------- TLS: *.ghov.net via Cloudflare DNS-01 ----------
  # Used by Caddy (fallback page) and dnsdist (DoT fallback).
  security.acme = {
    acceptTerms = true;
    defaults.email = "acme@ghov.net";
    certs.${certName} = {
      domain = certName;
      extraDomainNames = [ "*.${certName}" ];
      dnsProvider = "cloudflare";
      dnsResolver = "1.1.1.1:53";
      environmentFile = config.sops.templates."acme-cloudflare.env".path;
      group = "acme";
      reloadServices = [ "caddy.service" "dnsdist.service" ];
    };
  };

  # ---------- HAProxy: 443/853 passthrough to the backend, Caddy/dnsdist as fallback ----------
  services.haproxy = {
    enable = true;
    config = ''
      global
          log /dev/log local0

      defaults
          log global
          timeout connect 5s
          timeout client 30s
          timeout server 30s

      frontend https
          bind :443
          mode tcp
          option tcplog
          default_backend server_https

      backend server_https
          mode tcp
          timeout tunnel 24d
          option tcpka
          server main ${backend}:443 check inter 5s fall 3 rise 2 on-marked-down shutdown-sessions on-marked-up shutdown-backup-sessions
          server fallback 127.0.0.1:8443 backup

      frontend http
          bind :80
          mode http
          http-request redirect scheme https code 301

      frontend dot
          bind :853
          mode tcp
          option tcplog
          option tcpka
          default_backend server_dot

      backend server_dot
          mode tcp
          timeout check 2s
          timeout tunnel 1h
          server main ${backend}:853 check inter 2s fall 2 rise 2 on-marked-down shutdown-sessions on-marked-up shutdown-backup-sessions
          server fallback 127.0.0.1:8853 backup
    '';
  };

  # ---------- Caddy: "backend down" page on 127.0.0.1:8443 ----------
  services.caddy = {
    enable = true;
    globalConfig = ''
      auto_https disable_redirects
    '';
    extraConfig = ''
      https://${certName}:8443, https://*.${certName}:8443 {
          bind 127.0.0.1
          tls ${certDir}/fullchain.pem ${certDir}/key.pem
          root * ${../files/www}
          try_files {path} /index.html
          file_server {
              status 503
          }
      }
    '';
  };
  users.users.caddy.extraGroups = [ "acme" ];
  # acme-<cert>.service puts a self-signed placeholder in place before the real cert is issued
  systemd.services.caddy = {
    wants = [ "acme-${certName}.service" ];
    after = [ "acme-${certName}.service" ];
  };

  # ---------- dnsdist: DNS for the mesh, DoT fallback on 127.0.0.1:8853 ----------
  users.users.dnsdist = {
    isSystemUser = true;
    group = "dnsdist";
    extraGroups = [ "acme" ];
  };
  users.groups.dnsdist = { };
  systemd.services.dnsdist = {
    description = "dnsdist DNS load balancer";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" "acme-${certName}.service" ];
    after = [ "network-online.target" "acme-${certName}.service" ];
    serviceConfig = {
      Type = "notify";
      ExecStartPre = "${pkgs.dnsdist}/bin/dnsdist --check-config --config ${dnsdistConf}";
      ExecStart = "${pkgs.dnsdist}/bin/dnsdist --supervised --disable-syslog --config ${dnsdistConf}";
      User = "dnsdist";
      Group = "dnsdist";
      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # ---------- Traefik: game ports (TCP + UDP) to the backend ----------
  services.traefik = {
    enable = true;
    staticConfigOptions = {
      log.level = "INFO";
      entryPoints =
        forPorts tcpPorts (p: lib.nameValuePair "tcp-${str p}" { address = ":${str p}"; })
        // forPorts udpPorts (p: lib.nameValuePair "udp-${str p}" { address = ":${str p}/udp"; });
    };
    dynamicConfigOptions = {
      tcp = {
        routers = forPorts tcpPorts (p: lib.nameValuePair "tcp-${str p}" {
          entryPoints = [ "tcp-${str p}" ];
          rule = "HostSNI(`*`)";
          service = "tcp-${str p}";
        });
        services = forPorts tcpPorts (p: lib.nameValuePair "tcp-${str p}" {
          loadBalancer.servers = [{ address = "${backend}:${str p}"; }];
        });
      };
      udp = {
        routers = forPorts udpPorts (p: lib.nameValuePair "udp-${str p}" {
          entryPoints = [ "udp-${str p}" ];
          service = "udp-${str p}";
        });
        services = forPorts udpPorts (p: lib.nameValuePair "udp-${str p}" {
          loadBalancer.servers = [{ address = "${backend}:${str p}"; }];
        });
      };
    };
  };
}
