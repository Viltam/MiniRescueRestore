#!/bin/bash
# Replace init script in build_initramfs.sh with init_template.sh
set -e

FILE="$(cd "$(dirname "$0")" && pwd)/build_initramfs.sh"
TEMPLATE="$(cd "$(dirname "$0")" && pwd)/init_template.sh"

START=$(grep -n 'cat > "\$INITDIR/init" << .*INIT' "$FILE" | head -1 | cut -d: -f1)
END=$(sed -n '/^INIT$/=' "$FILE" | tail -1)

echo "Init heredoc: lines $START to $END"

# Create temp file
TMP=$(mktemp)

# Copy header (line 1 to START-1)
sed -n "1,$((START-1))p" "$FILE" > "$TMP"

# Insert the new init template
echo "cat > \"\$INITDIR/init\" << 'INIT'" >> "$TMP"
cat "$TEMPLATE" >> "$TMP"
echo "INIT" >> "$TMP"

# Copy footer (line END+1 to EOF)
TOTAL=$(wc -l < "$FILE")
sed -n "$((END+1)),$TOTAL p" "$FILE" >> "$TMP"

# Replace original
mv "$TMP" "$FILE"
chmod +x "$FILE"

echo "Done. Lines: $(wc -l < "$FILE")"
bash -n "$FILE" && echo "✅ Syntax OK"
