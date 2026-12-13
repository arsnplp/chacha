#!/usr/bin/env bash
# Mise en ligne du site Chacha sur le VPS (Ubuntu/Debian, à lancer en root).
#
#   DOMAIN=exemple.com bash vps-setup.sh          installe le site + le déploiement automatique
#   DOMAIN=exemple.com bash vps-setup.sh https    à relancer une fois le DNS pointé : active HTTPS
#
# Le script ne touche à aucun autre site du serveur : il ajoute un dossier, une config nginx
# et un minuteur systemd, tous au nom du domaine.
set -euo pipefail

: "${DOMAIN:?Indiquez le domaine : DOMAIN=exemple.com bash vps-setup.sh}"
REPO="https://github.com/arsnplp/chacha.git"
WEBROOT="/var/www/$DOMAIN"
CONF="/etc/nginx/sites-available/$DOMAIN"
UNIT="chacha-deploy"

if [ "${1:-}" = "https" ]; then
  if [ -n "${CERTBOT_EMAIL:-}" ]; then MAIL=(-m "$CERTBOT_EMAIL"); else MAIL=(--register-unsafely-without-email); fi
  certbot --nginx -d "$DOMAIN" -d "www.$DOMAIN" --non-interactive --agree-tos --redirect "${MAIL[@]}"
  nginx -t && systemctl reload nginx
  echo "HTTPS actif : https://$DOMAIN"
  exit 0
fi

echo "== 1. Paquets"
command -v nginx >/dev/null && command -v git >/dev/null && command -v certbot >/dev/null || {
  apt-get update
  apt-get install -y nginx git certbot python3-certbot-nginx
}

echo "== 2. Code du site"
if [ -d "$WEBROOT/.git" ]; then
  git -C "$WEBROOT" fetch --quiet origin main && git -C "$WEBROOT" reset --quiet --hard origin/main
else
  git clone --branch main --depth 1 "$REPO" "$WEBROOT"
fi

echo "== 3. Déploiement automatique (GitHub -> VPS, toutes les minutes)"
cat > /usr/local/bin/$UNIT.sh <<EOF
#!/usr/bin/env bash
# Récupère la branche main de GitHub ; ne fait rien s'il n'y a pas de nouveauté.
set -euo pipefail
cd "$WEBROOT"
git fetch --quiet --depth 1 origin main
[ "\$(git rev-parse HEAD)" = "\$(git rev-parse origin/main)" ] && exit 0
git reset --quiet --hard origin/main
echo "Site mis à jour : \$(git log -1 --format='%h %s')"
EOF
chmod +x /usr/local/bin/$UNIT.sh
cat > /etc/systemd/system/$UNIT.service <<EOF
[Unit]
Description=Mise à jour du site Chacha depuis GitHub
[Service]
Type=oneshot
ExecStart=/usr/local/bin/$UNIT.sh
EOF
cat > /etc/systemd/system/$UNIT.timer <<EOF
[Unit]
Description=Vérifie GitHub chaque minute pour le site Chacha
[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now $UNIT.timer

echo "== 4. Nginx"
if [ ! -f "$CONF" ]; then
cat > "$CONF" <<EOF
# Chacha Pilates : site statique servi depuis le dépôt cloné (certbot ajoute HTTPS ensuite)

# www -> sans www
server {
    listen 80;
    listen [::]:80;
    server_name www.$DOMAIN;
    return 301 https://$DOMAIN\$request_uri;
}

server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;

    root $WEBROOT;
    index index.html;

    gzip on;
    gzip_vary on;
    gzip_min_length 1024;
    gzip_types text/plain text/css application/javascript application/json image/svg+xml;

    # Dossiers techniques jamais servis
    location ~ /\.(?!well-known) { return 404; }
    location ^~ /deploy/ { return 404; }

    # Médias et polices : cache long. Page : toujours revalidée, pour voir les mises à jour tout de suite.
    location ~* \.(woff2?|otf|ttf|jpe?g|png|webp|svg|ico|mp4|webm)\$ { expires 30d; add_header Cache-Control "public"; }
    # (nginx n'hérite pas des add_header du serveur dans un bloc qui en a : on les répète ici)
    location ~* \.html\$ { add_header Cache-Control "no-cache"; add_header X-Content-Type-Options nosniff always; add_header Referrer-Policy strict-origin-when-cross-origin always; }

    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;

    error_page 404 /404.html;
    location / { try_files \$uri \$uri/ =404; }
}
EOF
fi
ln -sf "$CONF" "/etc/nginx/sites-enabled/$DOMAIN"
nginx -t && systemctl reload nginx

echo
echo "Terminé. Le site est servi en HTTP pour $DOMAIN."
echo "Quand le DNS pointe sur ce serveur :  DOMAIN=$DOMAIN bash vps-setup.sh https"
