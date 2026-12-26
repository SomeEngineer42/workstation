#!/bin/bash
# Become the host user, so files get the right owner and ssh finds ~/.ssh
# (ssh takes the home directory from /etc/passwd, not from $HOME).
# common/bin/tools sets HOST_*; without them, just run the command.
set -euo pipefail

[[ -n "${HOST_UID:-}" ]] || exec "$@"

if [[ "$HOST_UID" == 0 ]]; then
    sed -i "s|^root:.*|root:x:0:0:root:$HOME:/bin/bash|" /etc/passwd
else
    sed -i -E "/^[^:]*:[^:]*:$HOST_UID:/d; /^$HOST_USER:/d" /etc/passwd
    echo "$HOST_USER:x:$HOST_UID:$HOST_GID::$HOME:/bin/bash" >>/etc/passwd
fi
grep -qE "^[^:]*:[^:]*:$HOST_GID:" /etc/group || echo "hostgroup:x:$HOST_GID:" >>/etc/group

# Docker creates the parents of bind mounts as root.
mkdir -p "$HOME/.config" "$HOME/.cache"
chown "$HOST_UID:$HOST_GID" "$HOME" "$HOME/.config" "$HOME/.cache"

groups="$HOST_GID"
[[ -S /var/run/docker.sock ]] && groups+=",$(stat -c %g /var/run/docker.sock)"
exec setpriv --reuid "$HOST_UID" --regid "$HOST_GID" --groups "$groups" -- "$@"
