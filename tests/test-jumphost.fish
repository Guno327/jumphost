#!/usr/bin/env fish
# Test a jumphost's public IP against the ghov.net sites without changing DNS.
# Usage: ./test-jumphost.fish <public-ip>

if test (count $argv) -ne 1
    echo "usage: "(status filename)" <public-ip>"
    exit 2
end

set ip $argv[1]
set sites media.ghov.net request.ghov.net data.ghov.net search.ghov.net
set fails 0

for site in $sites
    # HTTPS through HAProxy -> server, with real cert verification
    set https (curl -s -o /dev/null --max-time 10 --resolve $site:443:$ip \
        -w '%{http_code} %{ssl_verify_result} %{time_total}' https://$site/)
    set code (string split ' ' -- $https)[1]
    set verify (string split ' ' -- $https)[2]
    set time (string split ' ' -- $https)[3]

    # HTTP should redirect to HTTPS
    set redir (curl -s -o /dev/null --max-time 10 --resolve $site:80:$ip \
        -w '%{http_code} %{redirect_url}' http://$site/)
    set rcode (string split ' ' -- $redir)[1]
    set rurl (string split ' ' -- $redir)[2]

    set https_status OK
    if test "$code" = 000
        set https_status "FAIL (no connection)"
    else if test "$code" = 503
        set https_status "FALLBACK (backend-down page)"
    else if test "$verify" != 0
        set https_status "FAIL (cert verify $verify)"
    else if test "$code" -ge 500
        set https_status "FAIL"
    end

    set redir_status OK
    if test "$rcode" != 301; or not string match -q "https://$site/*" -- $rurl
        set redir_status "FAIL ($rcode $rurl)"
    end

    printf '%-20s https %s %ss  %s | http->https %s\n' $site $code $time $https_status $redir_status

    if string match -q 'FAIL*' -- $https_status $redir_status
        set fails (math $fails + 1)
    end
end

if test $fails -eq 0
    echo "all sites passed via $ip"
else
    echo "$fails site(s) failed via $ip"
    exit 1
end
