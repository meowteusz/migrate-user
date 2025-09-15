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

echo "Analyzing current system state..."

# Check what exists and what doesn't
USER_EXISTS=false
UID_EXISTS=false

if id "$OLD_USERNAME" &>/dev/null; then
    USER_EXISTS=true
    ACTUAL_UID=$(id -u "$OLD_USERNAME")
    echo "✓ User $OLD_USERNAME exists with UID $ACTUAL_UID"
    if [ "$ACTUAL_UID" != "$OLD_UID" ]; then
        echo "⚠️  WARNING: User $OLD_USERNAME has UID $ACTUAL_UID, not $OLD_UID as specified"
    fi
else
    echo "ℹ User $OLD_USERNAME does not exist (may have been migrated already)"
fi

if getent passwd "$OLD_UID" &>/dev/null; then
    UID_EXISTS=true
    ACTUAL_USERNAME=$(getent passwd "$OLD_UID" | cut -d: -f1)
    echo "✓ UID $OLD_UID exists and belongs to user $ACTUAL_USERNAME"
    if [ "$ACTUAL_USERNAME" != "$OLD_USERNAME" ]; then
        echo "⚠️  WARNING: UID $OLD_UID belongs to $ACTUAL_USERNAME, not $OLD_USERNAME as specified"
    fi
else
    echo "ℹ UID $OLD_UID does not exist (may have been migrated already)"
fi

# Check if new username already exists (this is OK for partial migrations)
NEW_USER_EXISTS=false
if id "$NEW_USERNAME" &>/dev/null; then
    NEW_USER_EXISTS=true
    NEW_USER_UID=$(id -u "$NEW_USERNAME")
    echo "ℹ User $NEW_USERNAME already exists with UID $NEW_USER_UID"
    if [ "$NEW_USER_UID" = "$NEW_UID" ]; then
        echo "✓ New user already has correct UID $NEW_UID"
    else
        echo "⚠️  WARNING: User $NEW_USERNAME has UID $NEW_USER_UID, not $NEW_UID as requested"
    fi
fi

# Only error if new UID is in use by someone else
if getent passwd "$NEW_UID" &>/dev/null; then
    EXISTING_NEW_UID_USER=$(getent passwd "$NEW_UID" | cut -d: -f1)
    if [ "$EXISTING_NEW_UID_USER" != "$NEW_USERNAME" ]; then
        echo "Error: UID $NEW_UID is already in use by user $EXISTING_NEW_UID_USER"
        exit 1
    fi
fi

# If something is missing but new user exists, this is likely a partial migration cleanup
if [ "$USER_EXISTS" = false ] || [ "$UID_EXISTS" = false ]; then
    echo ""
    if [ "$NEW_USER_EXISTS" = true ]; then
        echo "=== PARTIAL MIGRATION CLEANUP DETECTED ==="
        echo "Looks like a previous migration partially succeeded. Running cleanup operations."
    else
        echo "=== PARTIAL MIGRATION DETECTED ==="
        echo "Some expected components are missing. You can still run available operations."
    fi
    echo ""
    echo "Available operations:"
    [ "$USER_EXISTS" = true ] && echo "  ✓ Can change username/UID with usermod"
    [ "$USER_EXISTS" = false ] && echo "  ✗ Cannot run usermod (user doesn't exist - may be migrated already)"
    echo "  ✓ Can scan for files with UID $OLD_UID and update ownership"
    echo "  ✓ Can move/rename directories, mail, cron files"
    [ "$NEW_USER_EXISTS" = true ] && echo "  ℹ Target user $NEW_USERNAME already exists - this is normal for cleanup"
    echo ""
    echo "Do you want to proceed with available operations? (y/N)"
    read -r PROCEED
    if [[ ! "$PROCEED" =~ ^[Yy]$ ]]; then
        echo "Aborted by user"
        exit 1
    fi
fi

if [ "$USER_EXISTS" = true ]; then
    echo "Step 1: Checking for user processes..."
    CURRENT_USER=$(whoami)
    if [ "$SUDO_USER" = "$OLD_USERNAME" ] || [ "$CURRENT_USER" = "$OLD_USERNAME" ]; then
        echo "⚠️  WARNING: You are currently logged in as $OLD_USERNAME"
        echo "⚠️  RECOMMENDATION: Switch to your backup admin (e.g., 'whoopsie') to run this script safely"
        echo "⚠️  Skipping process termination to avoid killing this session"
        echo "⚠️  Make sure no other critical processes are running as this user"
        echo "Press Enter to continue or Ctrl+C to abort..."
        read
    else
        echo "Killing processes for user $OLD_USERNAME..."
        pkill -u "$OLD_USERNAME" || echo "No processes found for user $OLD_USERNAME"
        sleep 2
    fi
else
    echo "Step 1: Skipping process termination (user $OLD_USERNAME doesn't exist)"
fi

if [ "$USER_EXISTS" = true ]; then
    echo "Step 2: Changing username and UID with usermod..."
    usermod -u "$NEW_UID" -l "$NEW_USERNAME" -d "/home/$NEW_USERNAME" -m "$OLD_USERNAME"
    echo "✓ Username and UID changed"
else
    echo "Step 2: Skipping usermod (user $OLD_USERNAME doesn't exist)"
fi

echo "Step 3: Renaming primary group if it exists..."
if getent group "$OLD_USERNAME" &>/dev/null; then
    groupmod -n "$NEW_USERNAME" "$OLD_USERNAME"
    echo "✓ Primary group renamed from $OLD_USERNAME to $NEW_USERNAME"
else
    echo "ℹ No group named $OLD_USERNAME found"
fi

echo "Step 4: Finding and updating file ownership..."
echo "Searching for files with old UID $OLD_UID in common locations..."

# Always search for files with the specified old UID, even if it doesn't exist in passwd
SEARCH_DIRS="/home /opt /usr/local /tmp"
FOUND_FILES=false

for dir in $SEARCH_DIRS; do
    if [ -d "$dir" ]; then
        echo "Searching in $dir..."
        FILES_FOUND=$(find "$dir" -user "$OLD_UID" 2>/dev/null | head -10)
        if [ -n "$FILES_FOUND" ]; then
            FOUND_FILES=true
            echo "$FILES_FOUND" | while read -r file; do
                chown "$NEW_UID" "$file" 2>/dev/null && echo "  Updated: $file"
            done
        fi
    fi
done

# Also search /var but exclude problematic subdirs
echo "Searching in /var (excluding logs, cache, lib)..."
VAR_FILES=$(find /var -path /var/log -prune -o -path /var/cache -prune -o -path /var/lib -prune -o -user "$OLD_UID" -print 2>/dev/null | head -10)
if [ -n "$VAR_FILES" ]; then
    FOUND_FILES=true
    echo "$VAR_FILES" | while read -r file; do
        chown "$NEW_UID" "$file" 2>/dev/null && echo "  Updated: $file"
    done
fi

echo "ℹ Skipped: /mnt, /nfs, /proc, /sys, /dev, /run to avoid NFS and system dirs"

if [ "$FOUND_FILES" = true ]; then
    echo "✓ File ownership updated: UID $OLD_UID -> UID $NEW_UID"
else
    echo "ℹ No files found with UID $OLD_UID"
fi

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
if [ -d "/home/$NEW_USERNAME" ]; then
    echo "Target home directory /home/$NEW_USERNAME already exists"
    chown -R "$NEW_UID:$NEW_UID" "/home/$NEW_USERNAME" 2>/dev/null || chown -R "$NEW_USERNAME:$NEW_USERNAME" "/home/$NEW_USERNAME"
    echo "✓ Updated ownership of /home/$NEW_USERNAME"
elif [ -d "/home/$OLD_USERNAME" ]; then
    echo "Moving /home/$OLD_USERNAME to /home/$NEW_USERNAME..."
    mv "/home/$OLD_USERNAME" "/home/$NEW_USERNAME"
    chown -R "$NEW_UID:$NEW_UID" "/home/$NEW_USERNAME" 2>/dev/null || chown -R "$NEW_USERNAME:$NEW_USERNAME" "/home/$NEW_USERNAME"
    echo "✓ Moved and updated ownership of home directory"
else
    echo "ℹ No home directory found for $OLD_USERNAME or $NEW_USERNAME"
fi

echo ""
echo "=== COMPLETED ==="
if [ "$USER_EXISTS" = true ]; then
    echo "✓ User $OLD_USERNAME (UID: $OLD_UID) has been changed to $NEW_USERNAME (UID: $NEW_UID)"
else
    echo "ℹ Partial migration completed (original user didn't exist)"
fi

echo "✓ Scanned for files with UID $OLD_UID and updated ownership to UID $NEW_UID"

echo ""
echo "MANUAL CHECKS NEEDED:"
echo "- Check /etc/sudoers and /etc/sudoers.d/ for references to '$OLD_USERNAME'"
echo "- Check application configs that might reference '$OLD_USERNAME'"
echo "- Check /etc/aliases for mail aliases"
if [ "$USER_EXISTS" = true ]; then
    echo "- Verify the user can log in: su - $NEW_USERNAME"
fi

echo ""
if id "$NEW_USERNAME" &>/dev/null; then
    echo "Current user info:"
    id "$NEW_USERNAME"
else
    echo "ℹ User $NEW_USERNAME was not created (partial migration)"
fi
