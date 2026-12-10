// Keep Spotify refresh credentials in the desktop Secret Service. Never
// write them to an app state file or pass them in process arguments.
#+build linux
package credential

import c "core:c/libc"
import "core:crypto"
import "core:strings"
import "core:sync"

foreign import secret "system:secret-1"
foreign import glib "system:glib-2.0"

@(default_calling_convention = "c", link_prefix = "secret_")
foreign secret {
	schema_new :: proc(name: cstring, flags: c.int, #c_vararg args: ..any) -> rawptr ---
	password_lookup_sync :: proc(schema, cancellable: rawptr, error: ^^G_Error, #c_vararg args: ..any) -> cstring ---
	password_store_sync :: proc(schema: rawptr, collection, label, password: cstring, cancellable: rawptr, error: ^^G_Error, #c_vararg args: ..any) -> c.int ---
	password_clear_sync :: proc(schema, cancellable: rawptr, error: ^^G_Error, #c_vararg args: ..any) -> c.int ---
	password_free :: proc(password: cstring) ---
}

@(default_calling_convention = "c", link_prefix = "g_")
foreign glib {
	error_free :: proc(error: ^G_Error) ---
}

G_Error :: struct {
	domain:  u32,
	code:    c.int,
	message: cstring,
}

// libsecret enum GType getters (e.g. secret_schema_attribute_type_get_type)
// are not thread-safe on first call; concurrent startup lookups otherwise
// poison the static GType to 0 and break every later keyring call.
keyring_mutex: sync.Mutex
cached_schema: rawptr

schema_handle :: proc() -> rawptr {
	if cached_schema == nil {
		cached_schema = schema_new(SERVICE, 0, cstring("slot"), c.int(0), cstring(nil))
	}
	return cached_schema
}

load :: proc(slot: Slot = .Playback) -> (token: string, found: bool) {
	sync.guard(&keyring_mutex)
	schema := schema_handle()
	if schema == nil {return "", false}
	failure: ^G_Error
	ptr := password_lookup_sync(
		schema,
		nil,
		&failure,
		cstring("slot"),
		SLOTS[slot].account,
		cstring(nil),
	)
	if failure != nil {error_free(failure); return "", false}
	if ptr == nil {return "", false}
	defer password_free(ptr)
	value := string(ptr)
	if len(value) == 0 {return "", false}
	return strings.clone(value), true
}

save :: proc(token: string, slot: Slot = .Playback) -> bool {
	if len(token) == 0 || strings.contains(token, "\x00") {return false}
	sync.guard(&keyring_mutex)
	schema := schema_handle()
	if schema == nil {return false}
	failure: ^G_Error
	c_token := strings.clone_to_cstring(token)
	defer {
		// A copy remains inside libsecret only after successful storage.
		crypto.zero_explicit(rawptr(c_token), len(token))
		delete(c_token)
	}
	ok := password_store_sync(
		schema,
		nil,
		SLOTS[slot].label,
		c_token,
		nil,
		&failure,
		cstring("slot"),
		SLOTS[slot].account,
		cstring(nil),
	)
	if failure != nil {error_free(failure); return false}
	return ok != 0
}

clear :: proc(slot: Slot = .Playback) -> bool {
	sync.guard(&keyring_mutex)
	schema := schema_handle()
	if schema == nil {return false}
	failure: ^G_Error
	ok := password_clear_sync(
		schema,
		nil,
		&failure,
		cstring("slot"),
		SLOTS[slot].account,
		cstring(nil),
	)
	if failure != nil {error_free(failure); return false}
	return ok != 0
}
