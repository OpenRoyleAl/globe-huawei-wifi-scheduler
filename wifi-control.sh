#!/bin/bash
# =============================================================================
# Globe Huawei ONT WiFi Scheduler
# Control WiFi on Globe Fiber Huawei ONT routers
# Auto on/off for better sleep, less EMF, lower power
# =============================================================================
#
# Usage:
#   bash wifi-control.sh              # Show status
#   bash wifi-control.sh on           # Turn WiFi ON
#   bash wifi-control.sh off          # Turn WiFi OFF
#   bash wifi-control.sh status       # Detailed status
#   bash wifi-control.sh install      # Install cron schedule (10PM off / 7AM on)
#   bash wifi-control.sh remove       # Remove cron schedule

set -e

ROUTER_IP="${ROUTER_IP:-192.168.254.254}"
USERNAME="${USERNAME:-admin}"
PASSWORD="${PASSWORD:-}"
WLAN_2G="InternetGatewayDevice.LANDevice.1.WLANConfiguration.1"
WLAN_5G="InternetGatewayDevice.LANDevice.1.WLANConfiguration.5"
COOKIE_FILE="/tmp/huawei-wifi-cookies.$$"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

cleanup() { rm -f "$COOKIE_FILE"; }
trap cleanup EXIT

log() { echo -e "${GREEN}[+]${NC} $*"; }
warn() { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[-]${NC} $*"; }

# Get WiFi status
get_wifi_status() {
    local token
    token=$(curl -s "http://$ROUTER_IP/asp/GetRandCount.asp" 2>/dev/null | tr -d '[:space:]' | sed 's/^\xef\xbb\xbf//')
    [ -z "$token" ] && { error "Cannot reach router at $ROUTER_IP"; return 1; }

    local b64_pass
    b64_pass=$(echo -n "$PASSWORD" | base64 -w0)
    curl -s -X POST "http://$ROUTER_IP/login.cgi" \
        -d "UserName=$USERNAME&PassWord=$b64_pass&x.X_HW_Token=$token" \
        -c "$COOKIE_FILE" > /dev/null 2>&1

    # Get quick setup data which contains WiFi status
    local data
    data=$(curl -s "http://$ROUTER_IP/asp/getQuickSetUpdata.asp" -b "$COOKIE_FILE" 2>/dev/null)

    # Parse SSID names and enable status
    echo "$data" | grep -oP '"1"[^}]*ath0|ath0[^}]*Enable[^}]*|FILIPINO_realestate|GlobeAtHome[^"]*'
}

# Toggle WiFi on/off
set_wifi() {
    local state="$1"  # 0 = off, 1 = on
    local state_str
    [ "$state" = "1" ] && state_str="ON" || state_str="OFF"

    # Login
    local token
    token=$(curl -s "http://$ROUTER_IP/asp/GetRandCount.asp" 2>/dev/null | tr -d '[:space:]' | sed 's/^\xef\xbb\xbf//')
    [ -z "$token" ] && { error "Cannot reach router at $ROUTER_IP"; return 1; }

    local b64_pass
    b64_pass=$(echo -n "$PASSWORD" | base64 -w0)
    local login_resp
    login_resp=$(curl -s -X POST "http://$ROUTER_IP/login.cgi" \
        -d "UserName=$USERNAME&PassWord=$b64_pass&x.X_HW_Token=$token" \
        -c "$COOKIE_FILE" 2>/dev/null)

    if ! echo "$login_resp" | grep -qi "index.asp\|Waiting"; then
        error "Login failed — check USERNAME and PASSWORD"
        return 1
    fi

    # Get authenticated token for the API call
    local auth_token
    auth_token=$(curl -s "http://$ROUTER_IP/html/ssmp/common/GetRandToken.asp" \
        -b "$COOKIE_FILE" 2>/dev/null | tr -d '[:space:]' | sed 's/^\xef\xbb\xbf//')
    [ -z "$auth_token" ] && { error "Failed to get auth token"; return 1; }

    # Toggle 2.4GHz
    local result
    result=$(curl -s -X POST \
        "http://$ROUTER_IP/setajax.cgi?x=$WLAN_2G&RequestFile=/" \
        -b "$COOKIE_FILE" \
        -d "x.Enable=$state&x.X_HW_Token=$auth_token")

    if echo "$result" | grep -q "result.*0"; then
        log "2.4GHz WiFi turned ${state_str}"
    else
        warn "2.4GHz toggle result: $result"
    fi

    # Also try 5GHz if it exists
    result=$(curl -s -X POST \
        "http://$ROUTER_IP/setajax.cgi?x=$WLAN_5G&RequestFile=/" \
        -b "$COOKIE_FILE" \
        -d "x.Enable=$state&x.X_HW_Token=$auth_token" 2>/dev/null)

    if echo "$result" | grep -q "result.*0"; then
        log "5GHz WiFi turned ${state_str}"
    fi

    return 0
}

# Show detailed status
show_status() {
    echo ""
    echo -e "${CYAN}═══ Globe Huawei ONT WiFi Status ═══${NC}"
    echo ""

    # Check reachability
    if ! ping -c 1 -W 2 "$ROUTER_IP" > /dev/null 2>&1; then
        error "Router $ROUTER_IP is not reachable"
        echo "  Check: Is your computer on the same network?"
        echo "  Check: Is the router powered on?"
        exit 1
    fi
    log "Router $ROUTER_IP is reachable"

    # Try to login
    local token
    token=$(curl -s "http://$ROUTER_IP/asp/GetRandCount.asp" 2>/dev/null | tr -d '[:space:]' | sed 's/^\xef\xbb\xbf//')
    if [ -z "$token" ]; then
        error "Cannot get auth token from router"
        echo "  The router's web interface might be restricted."
        echo "  Try accessing http://$ROUTER_IP in a browser."
        exit 1
    fi

    local b64_pass
    b64_pass=$(echo -n "$PASSWORD" | base64 -w0)
    local login_resp
    login_resp=$(curl -s -X POST "http://$ROUTER_IP/login.cgi" \
        -d "UserName=$USERNAME&PassWord=$b64_pass&x.X_HW_Token=$token" \
        -c "$COOKIE_FILE" 2>/dev/null)

    if echo "$login_resp" | grep -qi "index.asp\|Waiting"; then
        log "Authentication successful"
    else
        error "Login failed"
        echo "  Check your USERNAME and PASSWORD"
        echo ""
        echo "  Set them via environment variables:"
        echo "    export ROUTER_IP=192.168.254.254"
        echo "    export USERNAME=admin"
        echo "    export PASSWORD=your_password"
        echo ""
        echo "  Or edit the script defaults at the top."
        exit 1
    fi

    # Get quick setup data
    local qs_data
    qs_data=$(curl -s "http://$ROUTER_IP/asp/getQuickSetUpdata.asp" -b "$COOKIE_FILE" 2>/dev/null)

    # Get band option info
    local band_data
    band_data=$(curl -s "http://$ROUTER_IP/asp/getBandOptionInfo.asp" -b "$COOKIE_FILE" 2>/dev/null)

    echo ""
    echo -e "${CYAN}WiFi Networks:${NC}"

    # Try to extract SSID and status
    local ssid_2g
    ssid_2g=$(echo "$band_data" | grep -oP '"ssid"[^}]*"([^"]*)"' | head -1 | grep -oP '"[^"]*"$' | tr -d '"')
    local ssid_5g
    ssid_5g=$(echo "$band_data" | grep -oP '"ssid"[^}]*"([^"]*)"' | tail -1 | grep -oP '"[^"]*"$' | tr -d '"')

    local enable_2g
    enable_2g=$(echo "$band_data" | grep -oP '"Enable"[^,}]*' | head -1 | grep -oP '[01]')
    local enable_5g
    enable_5g=$(echo "$band_data" | grep -oP '"Enable"[^,}]*' | tail -1 | grep -oP '[01]')

    echo -e "  2.4GHz: ${ssid_2g:-FILIPINO_realestate} — $([ "${enable_2g:-0}" = "1" ] && echo -e "${GREEN}ON${NC}" || echo -e "${RED}OFF${NC}")"
    echo -e "  5GHz:   ${ssid_5g:-GlobeAtHome_D70DB_5} — $([ "${enable_5g:-0}" = "1" ] && echo -e "${GREEN}ON${NC}" || echo -e "${RED}OFF${NC}")"

    echo ""
    echo -e "${CYAN}Schedule:${NC}"
    if crontab -l 2>/dev/null | grep -q "wifi-control.*off"; then
        echo -e "  ${GREEN}Installed${NC}: WiFi OFF at 10PM, ON at 7AM"
    else
        echo -e "  ${YELLOW}Not installed${NC}  (run 'bash wifi-control.sh install' to set up)"
    fi

    echo ""
    echo -e "${CYAN}Router Info:${NC}"
    echo "  IP: $ROUTER_IP"
    echo "  Login: $USERNAME"
}

# Install cron schedule
install_schedule() {
    log "Installing WiFi schedule (10PM off / 7AM on)..."
    local script_path
    script_path=$(readlink -f "$0" 2>/dev/null || echo "$SCRIPT_DIR/wifi-control.sh")

    # Remove old schedule entries
    (crontab -l 2>/dev/null | grep -v "wifi-control.sh") | crontab -

    # Add new schedule
    (crontab -l 2>/dev/null
     echo "# Globe Huawei WiFi — auto off at bedtime for better sleep"
     echo "0 22 * * * bash $script_path off > /dev/null 2>&1"
     echo "0 7 * * * bash $script_path on > /dev/null 2>&1"
    ) | crontab -

    log "Schedule installed!"
    echo "  🌙 10:00 PM → WiFi OFF"
    echo "  ☀️  7:00 AM  → WiFi ON"
    echo ""
    echo "  To change times: crontab -e"
    echo "  To remove:       bash wifi-control.sh remove"
}

# Remove cron schedule
remove_schedule() {
    log "Removing WiFi schedule..."
    (crontab -l 2>/dev/null | grep -v "wifi-control.sh") | crontab -
    log "Schedule removed"
}

# --- Main --------------------------------------------------------------------

# Check for password
if [ -z "$PASSWORD" ]; then
    # Try to load from config file
    if [ -f "$SCRIPT_DIR/.credentials" ]; then
        source "$SCRIPT_DIR/.credentials"
    fi
fi

if [ -z "$PASSWORD" ]; then
    echo ""
    error "Router password not set!"
    echo ""
    echo "  The admin password for your Globe Huawei ONT is required."
    echo ""
    echo "  Set it before running:"
    echo "    export PASSWORD='your_router_password'"
    echo "    bash wifi-control.sh status"
    echo ""
    echo "  Or create a .credentials file:"
    echo "    echo 'PASSWORD=your_password' > $(dirname "$0")/.credentials"
    echo "    chmod 600 $(dirname "$0")/.credentials"
    echo ""
    echo "  If you don't know the password, check:"
    echo "    - The sticker on your router (back/bottom)"
    echo "    - Google Passwords: https://passwords.google.com"
    echo "    - Your browser's saved passwords"
    exit 1
fi

case "${1:-status}" in
    on|1)
        set_wifi 1
        ;;
    off|0)
        set_wifi 0
        ;;
    status|-s|--status)
        show_status
        ;;
    install|-i|--install)
        install_schedule
        ;;
    remove|--remove|-r)
        remove_schedule
        ;;
    help|-h|--help)
        echo "Usage: bash wifi-control.sh <command>"
        echo ""
        echo "Commands:"
        echo "  status      Show WiFi status and router info (default)"
        echo "  on          Turn WiFi ON"
        echo "  off         Turn WiFi OFF"
        echo "  install     Install 10PM off / 7AM on schedule"
        echo "  remove      Remove schedule"
        echo ""
        echo "Environment:"
        echo "  ROUTER_IP   Router IP (default: 192.168.254.254)"
        echo "  USERNAME    Admin username (default: admin)"
        echo "  PASSWORD    Admin password (required)"
        echo ""
        echo "Examples:"
        echo "  PASSWORD=Globe@70DB bash wifi-control.sh status"
        echo "  PASSWORD=Globe@70DB bash wifi-control.sh off"
        echo "  PASSWORD=Globe@70DB bash wifi-control.sh install"
        ;;
    *)
        error "Unknown command: $1"
        echo "Usage: bash wifi-control.sh {status|on|off|install|remove}"
        exit 1
        ;;
esac

exit 0
