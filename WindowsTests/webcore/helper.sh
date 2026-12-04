#!/bin/sh
# Plays harbor-signin for webcore.c: one request line in, one reply line out (docs/ARCHITECTURE.md §9). Who is
# signed in is a file in the bottle. A sign-in succeeds only when the request arrives as the test made it, so a
# request mangled on the way shows up as a failed check.
read -r request
state="$WINEPREFIX/webcore-signed-in"
account='user_name=anna%40example.com&account_id=00000000-0000-0000-1234-56789abcdef0'
token() { printf 'status=0&%s&token=access_token%%3DA-%s%%26token_type%%3Dbearer%%26expires_in%%3D3600\n' "$account" "$1"; }
case "&$request&" in
*"&mode=account&"*)
    if [ -f "$state" ]; then echo "status=0&$account"; else echo "status=3"; fi ;;
*"&mode=silent&"*)
    case "&$request&" in *"&authority=consumers&"*) [ -f "$state" ] && { token silent; exit 0; } ;; esac
    echo "status=3" ;;
*"&mode=interactive&"*)
    case "&$request&" in
    *"&client_id=00000000DEADBEEF&scope=service%3A%3Aexample.invalid%3A%3AMBI_SSL%20openid%20profile&hint=anna%40example.com&authority=consumers&"*)
        : > "$state"; token interactive ;;
    *) echo "status=5" ;;
    esac ;;
*"&mode=sign-out&"*)
    rm -f "$state"; echo "status=0" ;;
*) echo "status=5" ;;
esac
