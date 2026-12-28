#!/usr/bin/env bash
# ══════════════════════════════════════════════════════════════════════
#  VITRIN-TRADE — نصب «دسک معاملاتی ایسترا» در مسیر مستقل روی سایت اصلی
#  آدرس نهایی:  https://vitrinnb.ir/astra-trade-0s9w
#
#  چه می‌کند:
#    • داشبورد ایسترا را در $WEBROOT/astra-trade-0s9w/index.html می‌گذارد
#    • دو location مستقل (^~ /astra-trade-0s9w/) بعد از server_name سایت اصلی
#      اضافه می‌کند → مسیر دسک قبل از رسیدن به اپ اصلی، مستقیماً توسط nginx
#      سرو می‌شود (چه اپ اصلی proxy باشد، چه استاتیک — تفاوتی ندارد)
#    • به فایل کانفیگ فقط «خط اضافه» می‌شود؛ هیچ خط موجودی تغییر یا حذف نمی‌شود
#    • قبل از هر کاری بکاپ کامل؛ nginx -t ؛ چک سلامت سایت اصلی قبل و بعد؛
#      در صورت مشکل، rollback خودکار
#
#  چه دست نمی‌زند:
#    • اپ VITRIN، pm2، دیتابیس، گواهی‌ها، بقیه server blockها و کانفیگ‌ها
#    • هیچ کلید خصوصی یا رمزی هم روی سرور ذخیره نمی‌شود (داشبورد فقط یک
#      فایل HTML است؛ کیف پول از مرورگر خودتان با Connect Wallet وصل می‌شود
#      و امضای هر معامله فقط در پنجره‌ی کیف پول خودتان انجام می‌شود)
#
#  اجرای مجدد امن است (idempotent) — برای به‌روزرسانی داشبورد، همان دو خط
#  نصب را دوباره اجرا کنید (بلوک قبلی خودکار جایگزین می‌شود).
# ══════════════════════════════════════════════════════════════════════
set -euo pipefail
export LC_ALL=C

# ── تنظیمات (با متغیر محیطی قابل override است) ──
PATH_URL="${PATH_URL:-astra-trade-0s9w}"                  # مسیر دسک معاملاتی
WEBROOT="${WEBROOT:-/var/www/vitrin-trade}"               # ریشه‌ی فایل‌های دسک
MAIN_HOST="${MAIN_HOST:-vitrinnb.ir}"                     # هاست سایت اصلی
DASH_MD5="${DASH_MD5:-91455b176cf8a152180ff82fced57b6c}"  # اثر انگشت داشبورد
DASH_FALLBACK_URL="${DASH_FALLBACK_URL:-https://astra-trade-0s9w.zai-ai.site/}"
NGX_BIN="${NGX_BIN:-nginx}"
NGX_ARGS="${NGX_ARGS:-}"                                  # مثلاً: -p /tmp/x -c /tmp/x/nginx.conf
NGX_SEARCH="${NGX_SEARCH:-/etc/nginx/sites-enabled /etc/nginx/conf.d /etc/nginx/nginx.conf}"
BACKUP_DIR="${BACKUP_DIR:-/root/vitrin-trade-backup}"
REQUIRE_ROOT="${REQUIRE_ROOT:-1}"
SKIP_CHECKS="${SKIP_CHECKS:-0}"

FINAL_URL="https://${MAIN_HOST}/${PATH_URL}"
TS="$(date +%s)"
RESTORE=()   # جفتهای «مسیر اصلی، فایل بکاپ» برای rollback

say(){ printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }
die(){ printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

rollback(){
  echo "→ برگشت به وضعیت قبل (rollback)..."
  local i real bak
  for ((i=0; i<${#RESTORE[@]}; i+=2)); do
    real="${RESTORE[i]}"; bak="${RESTORE[i+1]}"
    if [ -s "$bak" ]; then cp "$bak" "$real"; echo "   بازیابی کانفیگ: $real"; fi
  done
  "$NGX_BIN" $NGX_ARGS -t >/dev/null 2>&1 && "$NGX_BIN" $NGX_ARGS -s reload 2>/dev/null || true
}

# کد HTTP سایت اصلی (اول مستقیم از خود سرور، بعد عمومی)
main_code(){
  local c
  c="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 --resolve "$MAIN_HOST:443:127.0.0.1" "https://$MAIN_HOST/" 2>/dev/null || true)"
  if [ -z "$c" ] || [ "$c" = "000" ]; then
    c="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 "https://$MAIN_HOST/" 2>/dev/null || true)"
  fi
  echo "${c:-000}"
}

# ═══════════════════════ ۱/۷ بررسی اولیه ═══════════════════════
say "۱/۷ بررسی اولیه"
if [ "$REQUIRE_ROOT" = "1" ]; then
  [ "$(id -u)" -eq 0 ] || die "این اسکریپت را با root اجرا کنید:  sudo bash setup.sh"
fi
for c in curl md5sum awk readlink install; do command -v "$c" >/dev/null 2>&1 || die "ابزار $c پیدا نشد"; done
command -v "$NGX_BIN" >/dev/null 2>&1 || die "nginx روی این سرور پیدا نشد (اگر nginx داخل docker است، اسکریپت را داخل همان کانتینر اجرا کنید)"
found_dir=0; for d in $NGX_SEARCH; do [ -e "$d" ] && found_dir=1; done
[ "$found_dir" = "1" ] || die "هیچ‌کدام از مسیرهای nginx پیدا نشد: $NGX_SEARCH"

BASE_MAIN="skip"
if [ "$SKIP_CHECKS" != "1" ]; then
  BASE_MAIN="$(main_code)"
  echo "   وضعیت فعلی سایت اصلی ($MAIN_HOST): HTTP $BASE_MAIN"
  [ "$BASE_MAIN" = "000" ] && die "سایت اصلی الان هم در دسترس نیست — اول وضعیت آن را بررسی کنید (یا SKIP_CHECKS=1)"
fi

# ═══════════════════════ ۲/۷ نصب داشبورد ═══════════════════════
say "۲/۷ آماده‌سازی و نصب داشبورد ایسترا"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC=""
if [ -s "$SCRIPT_DIR/../dashboard/index.html" ]; then
  SRC="$SCRIPT_DIR/../dashboard/index.html"; echo "   منبع: فایل داخل همین ریپو (dashboard/index.html)"
elif [ -s /tmp/astra-dashboard.html ]; then
  # اگر از پیش‌نمایش دانلود شده باشد، تگ badge محیط پیش‌نمایش حذف می‌شود (روی فایل تمیز بی‌اثر است)
  sed -i 's|<script src="/\.__zcode/zcode-site\.js"[^>]*></script>||' /tmp/astra-dashboard.html || true
  SRC="/tmp/astra-dashboard.html"; echo "   منبع: /tmp/astra-dashboard.html"
else
  echo "   دانلود از منبع پشتیبان: $DASH_FALLBACK_URL"
  curl -fsSL --max-time 180 "$DASH_FALLBACK_URL" -o /tmp/astra-download.html \
    || die "دانلود ناموفق — فایل داشبورد را در /tmp/astra-dashboard.html بگذارید و دوباره اجرا کنید"
  # حذف تگ badge محیط پیش‌نمایش (فقط در نسخه‌ی آنلاینِ پیش‌نمایش هست)
  sed -i 's|<script src="/\.__zcode/zcode-site\.js"[^>]*></script>||' /tmp/astra-download.html || true
  SRC="/tmp/astra-download.html"
fi
GOT_MD5="$(md5sum "$SRC" | awk '{print $1}')"
[ "$GOT_MD5" = "$DASH_MD5" ] || die "md5 داشبورد مطابق نیست (گرفته‌شده: $GOT_MD5) — فایل ناقص است؛ نصب متوقف شد و هیچ تغییری اعمال نشد"
mkdir -p "$WEBROOT/$PATH_URL"
install -m 0644 "$SRC" "$WEBROOT/$PATH_URL/index.html"
echo "   ✓ داشبورد نصب شد و md5 آن تأیید شد"

# ═══════════════════════ ۳/۷ یافتن کانفیگ nginx سایت اصلی ═══════════════════════
say "۳/۷ یافتن کانفیگ nginx سایت اصلی"
# فایلهای کاندید: هر جایی که نام دامنه آمده باشد؛ بعد با تطبیق دقیق token فیلتر می‌شوند
CANDS="$(grep -Rl "$MAIN_HOST" $NGX_SEARCH 2>/dev/null | sort -u || true)"
NGX_FILE=""
EXTRAS=""
for f in $CANDS; do
  [ -f "$f" ] || continue
  if awk -v h="$MAIN_HOST" '
        { if ($0 ~ /^[[:space:]]*server_name[[:space:]]/) {
            body=$0; sub(/^[[:space:]]*server_name[[:space:]]+/,"",body); sub(/[;].*$/,"",body)
            n=split(body,t,/[[:space:]]+/)
            for(i=1;i<=n;i++) if(t[i]==h) found=1
        } }
        END{ exit found?0:1 }' "$f"; then
    if [ -z "$NGX_FILE" ]; then NGX_FILE="$f"; else EXTRAS="$EXTRAS $f"; fi
  fi
done
if [ -z "$NGX_FILE" ]; then
  echo "   برای راهنمایی، server_nameهای فعال nginx:"
  "$NGX_BIN" $NGX_ARGS -T 2>/dev/null | grep -nE '^[[:space:]]*server_name' | head -20 || true
  die "کانفیگ حاوی «server_name ... $MAIN_HOST ...» پیدا نشد — مسیر کانفیگ را دستی بررسی کنید"
fi
[ -n "$EXTRAS" ] && echo "   ⚠ در این فایل‌ها هم server_name $MAIN_HOST هست (ویرایش نشدند):$EXTRAS"
NGX_REAL="$(readlink -f "$NGX_FILE")"
echo "   ✓ کانفیگ هدف: $NGX_REAL"

# ═══════════════════════ ۴/۷ افزودن location مستقل ═══════════════════════
say "۴/۷ افزودن location مستقل (فقط خط اضافه؛ هیچ خطی تغییر نمی‌کند)"
mkdir -p "$BACKUP_DIR"
"$NGX_BIN" $NGX_ARGS -T > "$BACKUP_DIR/nginx-full-before-$TS.conf" 2>/dev/null || true
cp "$NGX_REAL" "$BACKUP_DIR/$(basename "$NGX_REAL").before-$TS"
RESTORE=("$NGX_REAL" "$BACKUP_DIR/$(basename "$NGX_REAL").before-$TS")

BLK="$(mktemp)"
cat > "$BLK" <<EOF
        # ─── VITRIN-TRADE-ASTRA-BEGIN ── دسک معاملاتی ایسترا (مسیر مستقل؛ برای حذف، همین بلوک را پاک کنید)
        location = /$PATH_URL { return 301 /$PATH_URL/; }
        location ^~ /$PATH_URL/ {
            root $WEBROOT;
            index index.html;
            try_files \$uri \$uri/ =404;
            add_header X-Content-Type-Options nosniff always;
            add_header Referrer-Policy no-referrer always;
            add_header Cache-Control "no-cache" always;
        }
        # ─── VITRIN-TRADE-ASTRA-END ──
EOF

set +e
awk -v h="$MAIN_HOST" -v blk="$(cat "$BLK")" '
  function isTarget(line,   body, n, t, i) {
    if (line !~ /^[[:space:]]*server_name[[:space:]]/) return 0
    body = line
    sub(/^[[:space:]]*server_name[[:space:]]+/, "", body)
    sub(/[;].*$/, "", body)
    n = split(body, t, /[[:space:]]+/)
    for (i = 1; i <= n; i++) if (t[i] == h) return 1
    return 0
  }
  # حذف بلوک قبلی خودمان (برای اجرای مجدد/به‌روزرسانی)
  inskip { if ($0 ~ /VITRIN-TRADE-ASTRA-END/) inskip = 0; next }
  $0 ~ /VITRIN-TRADE-ASTRA-BEGIN/ { inskip = 1; next }
  { print
    if (isTarget($0)) { print blk; nins++ }
  }
  END { if (nins == 0) exit 3 }
' "$NGX_REAL" > "$NGX_REAL.new"
AWKRC=$?
set -e
rm -f "$BLK"
if [ $AWKRC -ne 0 ]; then
  rm -f "$NGX_REAL.new"
  die "در فایل انتخاب‌شده server_name فعال «$MAIN_HOST» یافت نشد — نصب متوقف شد و هیچ تغییری اعمال نشد"
fi
# محتوای جدید داخل همان inode قبلی (مجوزها و مالکیت حفظ می‌شود)
cat "$NGX_REAL.new" > "$NGX_REAL" && rm -f "$NGX_REAL.new"
NINS="$(grep -c 'VITRIN-TRADE-ASTRA-BEGIN' "$NGX_REAL" || true)"
echo "   ✓ بلوک location به $NINS server-block اضافه شد (سرورهای ۸۰ و ۴۴۳ سایت اصلی)"

# ═══════════════════════ ۵/۷ تست و reload ═══════════════════════
say "۵/۷ تست کانفیگ و reload بدون توقف سرویس"
"$NGX_BIN" $NGX_ARGS -t 2>&1 || { rollback; die "nginx -t ناموفق — rollback انجام شد و هیچ تغییری باقی نماند"; }
"$NGX_BIN" $NGX_ARGS -s reload 2>/dev/null || { rollback; die "reload ناموفق — rollback انجام شد"; }
sleep 2

# ═══════════════════════ ۶/۷ راستی‌آزمایی ═══════════════════════
say "۶/۷ راستی‌آزمایی نهایی"
if [ "$SKIP_CHECKS" != "1" ]; then
  NOW_MAIN="$(main_code)"
  echo "   سایت اصلی بعد از تغییر: HTTP $NOW_MAIN"
  [ "$NOW_MAIN" = "$BASE_MAIN" ] || { rollback; die "کد سایت اصلی تغییر کرد ($BASE_MAIN ← $NOW_MAIN) — rollback انجام شد"; }
  DESK_CODE="$(curl -sk -o /tmp/astra-served-$TS.html -w '%{http_code}' --max-time 20 --resolve "$MAIN_HOST:443:127.0.0.1" "https://$MAIN_HOST/$PATH_URL/" 2>/dev/null || true)"
  if [ -z "$DESK_CODE" ] || [ "$DESK_CODE" = "000" ]; then
    DESK_CODE="$(curl -sk -o /tmp/astra-served-$TS.html -w '%{http_code}' --max-time 20 "https://$MAIN_HOST/$PATH_URL/" 2>/dev/null || true)"
  fi
  REDIR_CODE="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 --resolve "$MAIN_HOST:443:127.0.0.1" "https://$MAIN_HOST/$PATH_URL" 2>/dev/null || true)"
  echo "   $MAIN_HOST/$PATH_URL/ : HTTP ${DESK_CODE:-000}   |   بدون اسلش: HTTP ${REDIR_CODE:-—}"
  if [ "${DESK_CODE:-000}" = "200" ] && [ "$(md5sum /tmp/astra-served-$TS.html 2>/dev/null | awk '{print $1}')" = "$DASH_MD5" ]; then
    echo "   ✓ محتوای سرو‌شده دقیقاً همان داشبورد تأییدشده است (md5)"
  else
    echo "   ⚠ راستی‌آزمایی محلی کامل نشد — اگر سایت پشت CDN است طبیعی است؛ از مرورگر تست کنید: $FINAL_URL"
  fi
  rm -f /tmp/astra-served-$TS.html
fi

# ═══════════════════════ ۷/۷ پایان ═══════════════════════
say "۷/۷ نصب کامل شد"
printf '\033[1;32m   ✅ آدرس دسک معاملاتی:  %s\033[0m\n' "$FINAL_URL"
echo "   • سایت اصلی $MAIN_HOST دست‌نخورده است (کد HTTP قبل و بعد یکسان)"
echo "   • بکاپ کامل کانفیگ قبل از تغییر: $BACKUP_DIR/"
echo
echo "   به‌روزرسانی داشبورد در آینده:"
echo "     git clone https://github.com/MohammadAPo/VITRIN-TRADE.git /tmp/vitrin-trade 2>/dev/null || git -C /tmp/vitrin-trade pull"
echo "     bash /tmp/vitrin-trade/server/setup.sh"
echo
echo "   حذف کامل دسک (در صورت نیاز):"
echo "     1) sed -i '/VITRIN-TRADE-ASTRA-BEGIN/,/VITRIN-TRADE-ASTRA-END/d' $NGX_REAL"
echo "     2) nginx -t && nginx -s reload"
echo "     3) rm -rf $WEBROOT"
