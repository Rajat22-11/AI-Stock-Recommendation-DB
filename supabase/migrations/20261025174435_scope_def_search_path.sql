alter function tracker_private.scope_def(text, text) set search_path = '';
revoke execute on function tracker_private.scope_def(text, text) from public, anon, authenticated;;
