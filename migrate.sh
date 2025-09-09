#!/bin/bash

# Script to change username and UID
# Usage: ./change-user-uid.sh OLD_USERNAME OLD_UID NEW_USERNAME NEW_UID

if [ $# -ne 4 ]; then
    echo "Usage: $0 OLD_USERNAME OLD_UID NEW_USERNAME NEW_UID"
    echo "Example: $0 john 1001 johnny 1005"
    exit 1
fi

OLD_USERNAME="$1"
OLD_UID="$2"
NEW_USERNAME="$3"
NEW_UID="$4"

echo "=== Changing user from $OLD_USERNAME (UID: $OLD_UID) to $NEW_USERNAME (UID: $NEW_UID) ==="

# Check if we're running as root
if [ "$EUID" -ne 0 ]; then
    echo "Error: This script must be run as root"
    exit 1
fi

# Check if old user exists
if ! id "$OLD_USERNAME" &>/dev/null; then
    echo "Error: User $OLD_USERNAME does not exist"
    exit 1
fi

# Check if new username already exists
if id "$NEW_USERNAME" &>/dev/null; then
    echo "Error: User $NEW_USERNAME already exists"
    exit 1
fi

# Check if new UID is already in use
if getent passwd "$NEW_UID" &>/dev/null; then
    echo "Error: UID $NEW_UID is already in use"
    exit 1
fi

echo "Step 1: Checking for user processes..."
CURRENT_USER=$(whoami)
if [ "$SUDO_USER" = "$OLD_USERNAME" ] || [ "$CURRENT_USER" = "$OLD_USERNAME" ]; then
    echo "⚠️  WARNING: You are currently logged in as $OLD_USERNAME"
    echo "⚠️  Skipping process termination to avoid killing this session"
    echo "⚠️  Make sure no other critical processes are running as this user"
    echo "Press Enter to continue or Ctrl+C to abort..."
    read
else
    echo "Killing processes for user $OLD_USERNAME..."
    pkill -u "$OLD_USERNAME" || echo "No processes found for user $OLD_USERNAME"
    sleep 2
fi

echo "Step 2: Changing username and UID with usermod..."
usermod -u "$NEW_UID" -l "$NEW_USERNAME" -d "/home/$NEW_USERNAME" -m "$OLD_USERNAME"
echo "✓ Username and UID changed"

echo "Step 3: Renaming primary group if it exists..."
if getent group "$OLD_USERNAME" &>/dev/null; then
    groupmod -n "$NEW_USERNAME" "$OLD_USERNAME"
    echo "✓ Primary group renamed from $OLD_USERNAME to $NEW_USERNAME"
else
    echo "ℹ No group named $OLD_USERNAME found"
fi

echo "Step 4: Finding and updating file ownership..."
echo "Searching for files with old UID $OLD_UID in common locations..."

# Search in specific directories, excluding NFS mounts and system dirs
SEARCH_DIRS="/home /opt /usr/local /tmp"
for dir in $SEARCH_DIRS; do
    if [ -d "$dir" ]; then
        echo "Searching in $dir..."
        find "$dir" -user "$OLD_UID" -exec chown "$NEW_USERNAME" {} \; -print 2>/dev/null | head -10
    fi
done

# Also search /var but exclude problematic subdirs
echo "Searching in /var (excluding logs, cache, lib)..."
find /var -path /var/log -prune -o -path /var/cache -prune -o -path /var/lib -prune -o -user "$OLD_UID" -exec chown "$NEW_USERNAME" {} \; -print 2>/dev/null | head -10

echo "✓ File ownership updated in common user locations"

echo "Step 5: Moving mail spool files..."
if [ -f "/var/mail/$OLD_USERNAME" ]; then
    mv "/var/mail/$OLD_USERNAME" "/var/mail/$NEW_USERNAME"
    echo "✓ Moved /var/mail/$OLD_USERNAME to /var/mail/$NEW_USERNAME"
fi
if [ -f "/var/spool/mail/$OLD_USERNAME" ]; then
    mv "/var/spool/mail/$OLD_USERNAME" "/var/spool/mail/$NEW_USERNAME"
    echo "✓ Moved /var/spool/mail/$OLD_USERNAME to /var/spool/mail/$NEW_USERNAME"
fi

echo "Step 6: Moving cron files..."
if [ -f "/var/spool/cron/crontabs/$OLD_USERNAME" ]; then
    mv "/var/spool/cron/crontabs/$OLD_USERNAME" "/var/spool/cron/crontabs/$NEW_USERNAME"
    chown "$NEW_USERNAME:crontab" "/var/spool/cron/crontabs/$NEW_USERNAME"
    echo "✓ Moved cron file for $OLD_USERNAME to $NEW_USERNAME"
else
    echo "ℹ No cron file found for $OLD_USERNAME"
fi

echo "Step 7: Updating home directory ownership..."
chown -R "$NEW_USERNAME:$NEW_USERNAME" "/home/$NEW_USERNAME"
echo "✓ Updated ownership of /home/$NEW_USERNAME"

echo ""
echo "=== COMPLETED ==="
echo "User $OLD_USERNAME (UID: $OLD_UID) has been changed to $NEW_USERNAME (UID: $NEW_UID)"
echo ""
echo "MANUAL CHECKS NEEDED:"
echo "- Check /etc/sudoers and /etc/sudoers.d/ for references to '$OLD_USERNAME'"
echo "- Check application configs that might reference '$OLD_USERNAME'"
echo "- Check /etc/aliases for mail aliases"
echo "- Verify the user can log in: su - $NEW_USERNAME"
echo ""
if id "$NEW_USERNAME" &>/dev/null; then
    echo "Current user info:"
    id "$NEW_USERNAME"
else
    echo "ℹ User $NEW_USERNAME was not created (partial migration)"
fi
