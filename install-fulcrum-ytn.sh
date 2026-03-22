#!/usr/bin/env bash
set -euo pipefail

if [[ -t 1 ]]; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_INFO='\033[36m'
    C_WARN='\033[33m'
    C_ERROR='\033[31m'
    C_OK='\033[32m'
    C_PHASE='\033[35m'
    C_CMD='\033[2m'
else
    C_RESET=''
    C_BOLD=''
    C_INFO=''
    C_WARN=''
    C_ERROR=''
    C_OK=''
    C_PHASE=''
    C_CMD=''
fi

PHASE_NO=0

log_info() {
    echo -e "${C_INFO}[INFO]${C_RESET} $*"
}

log_warn() {
    echo -e "${C_WARN}[WARN]${C_RESET} $*"
}

log_ok() {
    echo -e "${C_OK}[OK]${C_RESET} $*"
}

phase() {
    PHASE_NO=$((PHASE_NO + 1))
    echo -e "${C_PHASE}${C_BOLD}=== [${PHASE_NO}] $* ===${C_RESET}"
}

log() {
    log_info "$*"
}

fail() {
    echo -e "${C_ERROR}[ERROR]${C_RESET} $*" >&2
    exit 1
}

VERBOSE=false
ACME_MODE="nginx"
FQDN=""

for arg in "$@"; do
    case "${arg}" in
        --acme-nginx)
            ACME_MODE="nginx"
            ;;
        --acme-apache)
            ACME_MODE="apache"
            ;;
        --verbose)
            VERBOSE=true
            ;;
        --*)
            fail "Unknown option: ${arg}. Use --acme-nginx, --acme-apache, or --verbose"
            ;;
        *)
            if [[ -n "${FQDN}" ]]; then
                fail "Unexpected argument: ${arg}. FQDN already set to '${FQDN}'."
            fi
            FQDN="${arg}"
            ;;
    esac
done

if [[ -z "${FQDN}" ]]; then
    echo "Usage: $0 <fqdn> [--acme-nginx|--acme-apache] [--verbose]"
    exit 1
fi

# Strict FQDN validation: ASCII letters, digits, hyphens, dots; 1-253 chars;
# labels must not start/end with a hyphen.
if ! [[ "${FQDN}" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)*[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] \
   || [[ ${#FQDN} -gt 253 ]]; then
    fail "Invalid FQDN: '${FQDN}'. Must be a valid hostname (ASCII letters, digits, hyphens, dots; max 253 chars)."
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LE_CERT_FILE="/etc/letsencrypt/live/${FQDN}/fullchain.pem"
LE_KEY_FILE="/etc/letsencrypt/live/${FQDN}/privkey.pem"
TLS_DIR="/etc/fulcrum-ytn/tls"
TLS_CERT_FILE="${TLS_DIR}/fullchain.pem"
TLS_KEY_FILE="${TLS_DIR}/privkey.pem"
CERTBOT_DEPLOY_HOOK_DIR="/etc/letsencrypt/renewal-hooks/deploy"
CERTBOT_DEPLOY_HOOK_FILE="${CERTBOT_DEPLOY_HOOK_DIR}/fulcrum-ytn-cert-sync.sh"

if [[ "${EUID}" -ne 0 ]]; then
    fail "This installer must run as root (sudo)."
fi

if [[ "${VERBOSE}" == true ]]; then
    if [[ -t 2 ]]; then
        export PS4="${C_CMD}+ [cmd] ${C_RESET}"
    else
        export PS4='+ [cmd] '
    fi
    set -x
fi

phase "Preflight"
log "Starting Fulcrum-YTN installation for FQDN: ${FQDN}"
log "Using install bundle directory: ${SCRIPT_DIR}"
log "ACME mode: ${ACME_MODE}"

if [[ ! -x "${SCRIPT_DIR}/bin/fulcrum-ytn" ]]; then
    fail "Missing binary: ${SCRIPT_DIR}/bin/fulcrum-ytn"
fi

if [[ ! -x "${SCRIPT_DIR}/bin/fulcrum-admin-ytn" ]]; then
    fail "Missing binary: ${SCRIPT_DIR}/bin/fulcrum-admin-ytn"
fi

log "Verifying DNS resolution for ${FQDN}."
if ! getent hosts "${FQDN}" >/dev/null 2>&1; then
    fail "DNS lookup failed for '${FQDN}'. Ensure the domain resolves before running this installer."
fi
log_ok "DNS resolution OK for ${FQDN}."

escaped_fqdn="$(printf '%s' "${FQDN}" | sed 's/[\\/&]/\\&/g')"

phase "TLS Certificate"
if [[ -s "${LE_CERT_FILE}" && -s "${LE_KEY_FILE}" ]]; then
    log "Existing Let's Encrypt certificate found for ${FQDN}; skipping certificate issuance."
else
    log "Let's Encrypt certificate not found for ${FQDN}; provisioning certbot prerequisites and challenge endpoint."

    if [[ "${ACME_MODE}" == "nginx" ]]; then
        log "Ensuring certbot + nginx integration is installed."
        apt-get update
        apt-get install -y certbot python3-certbot-nginx nginx

        if ! grep -Rqs -- "${FQDN}" /etc/nginx/sites-enabled; then
            log "No nginx site found for ${FQDN}; creating secure HTTP:80 config for ACME validation."
            install -d -m 750 -o www-data -g www-data "/var/www/http/${FQDN}"

            if [[ ! -f "${SCRIPT_DIR}/nginx-fqdn-http80.conf.template" ]]; then
                fail "Missing template: ${SCRIPT_DIR}/nginx-fqdn-http80.conf.template"
            fi

            sed "s/__FQDN__/${escaped_fqdn}/g" "${SCRIPT_DIR}/nginx-fqdn-http80.conf.template" > "/etc/nginx/sites-available/${FQDN}.conf"
            ln -snf "/etc/nginx/sites-available/${FQDN}.conf" "/etc/nginx/sites-enabled/${FQDN}.conf"

            nginx -t
            systemctl reload nginx
        else
            log "Detected existing nginx site config referencing ${FQDN}; leaving it unchanged."
        fi

        log "Running certbot (nginx) for ${FQDN}."
        certbot -v --nginx -d "${FQDN}"
    else
        log "Ensuring certbot + apache integration is installed."
        apt-get update
        apt-get install -y certbot python3-certbot-apache apache2

        if ! grep -Rqs -- "${FQDN}" /etc/apache2/sites-enabled; then
            log "No apache2 site found for ${FQDN}; creating secure HTTP:80 config for ACME validation."
            install -d -m 750 -o www-data -g www-data "/var/www/http/${FQDN}"

            if [[ ! -f "${SCRIPT_DIR}/apache-fqdn-http80.conf.template" ]]; then
                fail "Missing template: ${SCRIPT_DIR}/apache-fqdn-http80.conf.template"
            fi

            sed "s/__FQDN__/${escaped_fqdn}/g" "${SCRIPT_DIR}/apache-fqdn-http80.conf.template" > "/etc/apache2/sites-available/${FQDN}.conf"

            a2enmod headers rewrite ratelimit setenvif
            a2ensite "${FQDN}.conf"

            apache2ctl -t
            systemctl reload apache2
        else
            log "Detected existing apache2 site config referencing ${FQDN}; leaving it unchanged."
        fi

        log "Running certbot (apache) for ${FQDN}."
        certbot -v --apache -d "${FQDN}"
    fi

    if [[ ! -s "${LE_CERT_FILE}" || ! -s "${LE_KEY_FILE}" ]]; then
        fail "Certificate files not found after certbot run for ${FQDN}."
    fi
fi

phase "Binaries and User"
log "Installing binaries into /usr/local/bin."
install -m 0755 "${SCRIPT_DIR}/bin/fulcrum-ytn" /usr/local/bin/fulcrum-ytn
install -m 0755 "${SCRIPT_DIR}/bin/fulcrum-admin-ytn" /usr/local/bin/fulcrum-admin-ytn

if ! getent group yenten >/dev/null 2>&1; then
    fail "System group 'yenten' does not exist. Install and configure yentend first."
fi

if ! id -u fulcrum-ytn >/dev/null 2>&1; then
    log "Creating system user fulcrum-ytn."
    useradd --system --home-dir /var/lib/fulcrum-ytn --create-home --shell /usr/sbin/nologin fulcrum-ytn
    log "Adding fulcrum-ytn to yenten group."
    usermod -aG yenten fulcrum-ytn
else
    log "System user fulcrum-ytn already exists."
fi

phase "TLS Sync Hook"
log "Creating runtime directories and syncing initial TLS files."
install -d -m 750 -o root -g fulcrum-ytn /etc/fulcrum-ytn
install -d -m 750 -o fulcrum-ytn -g fulcrum-ytn /var/lib/fulcrum-ytn
install -d -m 750 -o root -g fulcrum-ytn "${TLS_DIR}"

install -m 640 -o root -g fulcrum-ytn "${LE_CERT_FILE}" "${TLS_CERT_FILE}"
install -m 640 -o root -g fulcrum-ytn "${LE_KEY_FILE}" "${TLS_KEY_FILE}"

log "Installing certbot deploy hook at ${CERTBOT_DEPLOY_HOOK_FILE}."
install -d -m 755 -o root -g root "${CERTBOT_DEPLOY_HOOK_DIR}"
cat > "${CERTBOT_DEPLOY_HOOK_FILE}" <<EOF
#!/usr/bin/env bash
set -euo pipefail

FQDN="${FQDN}"
TLS_DIR="${TLS_DIR}"
TLS_CERT_FILE="${TLS_CERT_FILE}"
TLS_KEY_FILE="${TLS_KEY_FILE}"

if [[ -n "\${RENEWED_DOMAINS:-}" ]]; then
    matched=0
    for domain in \${RENEWED_DOMAINS}; do
        if [[ "\${domain}" == "\${FQDN}" ]]; then
            matched=1
            break
        fi
    done
    if [[ "\${matched}" -ne 1 ]]; then
        exit 0
    fi
fi

SRC_DIR="\${RENEWED_LINEAGE:-/etc/letsencrypt/live/\${FQDN}}"
SRC_CERT_FILE="\${SRC_DIR}/fullchain.pem"
SRC_KEY_FILE="\${SRC_DIR}/privkey.pem"

if [[ ! -s "\${SRC_CERT_FILE}" || ! -s "\${SRC_KEY_FILE}" ]]; then
    echo "fulcrum-ytn-cert-sync: source cert files missing for \${FQDN}" >&2
    exit 1
fi

install -d -m 750 -o root -g fulcrum-ytn "\${TLS_DIR}"
install -m 640 -o root -g fulcrum-ytn "\${SRC_CERT_FILE}" "\${TLS_CERT_FILE}"
install -m 640 -o root -g fulcrum-ytn "\${SRC_KEY_FILE}" "\${TLS_KEY_FILE}"

if systemctl is-active --quiet fulcrum-ytn.service; then
    systemctl reload fulcrum-ytn.service || systemctl restart fulcrum-ytn.service
fi
EOF
chmod 700 "${CERTBOT_DEPLOY_HOOK_FILE}"

phase "Compliance Checks"
log "Running compliance checks (standard baseline)."
if command -v ufw >/dev/null 2>&1; then
    log "UFW detected. Allowing Fulcrum TLS ports 50002/tcp (ssl) and 50004/tcp (wss)."
    ufw allow 50002/tcp
    ufw allow 50004/tcp

    UFW_STATUS="$(ufw status verbose || true)"

    if ! printf '%s\n' "${UFW_STATUS}" | grep -qi '^Status: active'; then
        fail "UFW is installed but not active. Enable it and re-run."
    fi

    if ! printf '%s\n' "${UFW_STATUS}" | grep -qi 'Default: deny (incoming)'; then
        fail "UFW default incoming policy is not deny. Set 'ufw default deny incoming' and re-run."
    fi

    if ! printf '%s\n' "${UFW_STATUS}" | grep -Eqi '(^|[[:space:]])50002/tcp([[:space:]]|$).*(ALLOW)'; then
        fail "UFW rule allowing 50002/tcp is missing after apply."
    fi

    if ! printf '%s\n' "${UFW_STATUS}" | grep -Eqi '(^|[[:space:]])50004/tcp([[:space:]]|$).*(ALLOW)'; then
        fail "UFW rule allowing 50004/tcp is missing after apply."
    fi

    for blocked_port in 50001 9982 9983; do
        if printf '%s\n' "${UFW_STATUS}" | grep -Eqi "(^|[[:space:]])${blocked_port}(/tcp|/udp)?([[:space:]]|$).*(ALLOW)"; then
            fail "UFW allows blocked sensitive port ${blocked_port}. Close it and re-run."
        fi
    done
    log_ok "UFW compliance checks passed."
else
    log_warn "ufw not installed, you have to check it for yourself."
fi

phase "Fulcrum Config"
if [[ ! -f /etc/fulcrum-ytn/fulcrum.conf ]]; then
    if [[ ! -f "${SCRIPT_DIR}/fulcrum.conf.template" ]]; then
        fail "Missing template: ${SCRIPT_DIR}/fulcrum.conf.template"
    fi

    log "Installing /etc/fulcrum-ytn/fulcrum.conf from template."
    sed "s/__FQDN__/${escaped_fqdn}/g" "${SCRIPT_DIR}/fulcrum.conf.template" > /etc/fulcrum-ytn/fulcrum.conf
    chown root:fulcrum-ytn /etc/fulcrum-ytn/fulcrum.conf
    chmod 640 /etc/fulcrum-ytn/fulcrum.conf
else
    log "Config already exists at /etc/fulcrum-ytn/fulcrum.conf; leaving unchanged."
fi

phase "Systemd Service"
if [[ ! -f /etc/systemd/system/fulcrum-ytn.service ]]; then
    if [[ ! -f "${SCRIPT_DIR}/fulcrum-ytn.service.template" ]]; then
        fail "Missing template: ${SCRIPT_DIR}/fulcrum-ytn.service.template"
    fi

    log "Installing and enabling systemd service fulcrum-ytn.service."
    install -m 0644 "${SCRIPT_DIR}/fulcrum-ytn.service.template" /etc/systemd/system/fulcrum-ytn.service
    systemctl daemon-reload
    systemctl enable --now fulcrum-ytn.service
else
    log "Systemd service already exists at /etc/systemd/system/fulcrum-ytn.service; leaving unchanged."
fi

phase "Completed"
log "Deploy hook installed: ${CERTBOT_DEPLOY_HOOK_FILE}"
log_ok "Fulcrum-YTN install bundle applied for ${FQDN}."
