// Native Keychain access with automatic 0600 local-file fallback if Keychain
// access is denied or unavailable. Refresh tokens never enter process arguments.
package credential

import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import cf "core:sys/darwin/CoreFoundation"
import security "core:sys/darwin/Security"

// Startup authorizes playback and library work on separate workers. Without
// this cache every worker read opens another Keychain permission dialog.
KEYCHAIN_OK :: cf.OSStatus(security.errSecSuccess)
KEYCHAIN_MISSING :: cf.OSStatus(security.errSecItemNotFound)
CREDENTIALS_FILE :: "credentials.json"

File_Store :: struct {
	playback:       string `json:"playback,omitempty"`,
	library:        string `json:"library,omitempty"`,
	library_client: string `json:"library_client,omitempty"`,
	soloist_key:    string `json:"soloist_key,omitempty"`,
}

keychain_cache: [Slot]string // owned; empty means no cached credential
use_file_fallback: bool
keychain_mutex: sync.Mutex

keychain_clear_entry :: proc(entry: ^string) {
	if len(entry^) > 0 {
		crypto.zero_explicit(raw_data(entry^), len(entry^))
	}
	delete(entry^)
	entry^ = ""
}

keychain_set_entry :: proc(entry: ^string, token: string) {
	keychain_clear_entry(entry)
	entry^ = strings.clone(token)
}

@(private)
file_store_slot :: proc(store: ^File_Store, slot: Slot) -> ^string {
	switch slot {
	case .Playback:
		return &store.playback
	case .Library:
		return &store.library
	case .Library_Client:
		return &store.library_client
	case .Soloist_Key:
		return &store.soloist_key
	}
	unreachable()
}

@(private)
wipe_file_store :: proc(store: ^File_Store) {
	for slot in Slot {
		keychain_clear_entry(file_store_slot(store, slot))
	}
}

@(private)
credentials_file_path :: proc(allocator := context.allocator) -> (path: string, ok: bool) {
	base, err := os.user_state_dir(context.allocator)
	if err != nil {return "", false}
	defer delete(base)
	if len(base) == 0 {return "", false}
	return fmt.aprintf("%s/spoti/%s", base, CREDENTIALS_FILE, allocator = allocator), true
}

@(private)
credentials_dir_ensure :: proc(path: string) -> bool {
	dir, _ := os.split_path(path)
	if len(dir) == 0 {return false}
	if os.make_directory_all(dir) == nil {return true}
	return os.is_dir(dir)
}

@(private)
file_read_store :: proc(path: string) -> (store: File_Store, ok: bool) {
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {return {}, false}
	defer {
		if len(bytes) > 0 {crypto.zero_explicit(raw_data(bytes), len(bytes))}
		delete(bytes)
	}
	if unmarshal_err := json.unmarshal(bytes, &store, allocator = context.allocator);
	   unmarshal_err != nil {
		#partial switch e in unmarshal_err {
		case json.Unsupported_Type_Error:
			delete(e.field, context.allocator)
		case json.Unknown_Field_Error:
			delete(e.field, context.allocator)
		}
		wipe_file_store(&store)
		return {}, false
	}
	return store, true
}

@(private)
file_write_store :: proc(path: string, store: File_Store) -> bool {
	if !credentials_dir_ensure(path) {return false}
	encoded, err := json.marshal(store, allocator = context.allocator)
	if err != nil {return false}
	defer {
		if len(encoded) > 0 {crypto.zero_explicit(raw_data(encoded), len(encoded))}
		delete(encoded)
	}
	tmp := fmt.aprintf("%s.%d.tmp", path, os.get_pid())
	defer delete(tmp)
	_ = os.remove(tmp)
	file, open_err := os.open(tmp, {.Write, .Create, .Excl}, {.Read_User, .Write_User})
	if open_err != nil {return false}
	written := false
	defer if !written {_ = os.remove(tmp)}
	remaining := encoded
	for len(remaining) > 0 {
		n, write_err := os.write(file, remaining)
		if write_err != nil || n <= 0 {
			_ = os.close(file)
			return false
		}
		remaining = remaining[n:]
	}
	if os.close(file) != nil {return false}
	if os.chmod(tmp, {.Read_User, .Write_User}) != nil {return false}
	if os.rename(tmp, path) != nil {return false}
	written = true
	return true
}

@(private)
file_load_at :: proc(path: string, slot: Slot) -> (token: string, found: bool) {
	store, ok := file_read_store(path)
	if !ok {return "", false}
	defer wipe_file_store(&store)
	value := file_store_slot(&store, slot)^
	if len(value) == 0 || strings.contains(value, "\x00") {return "", false}
	return strings.clone(value), true
}

@(private)
file_save_at :: proc(path: string, slot: Slot, token: string) -> bool {
	store, _ := file_read_store(path)
	defer wipe_file_store(&store)
	keychain_set_entry(file_store_slot(&store, slot), token)
	return file_write_store(path, store)
}

@(private)
file_clear_at :: proc(path: string, slot: Slot) -> bool {
	store, _ := file_read_store(path)
	defer wipe_file_store(&store)
	keychain_clear_entry(file_store_slot(&store, slot))
	return file_write_store(path, store)
}

@(private)
fallback_active :: proc() -> bool {
	if use_file_fallback {return true}
	path, ok := credentials_file_path()
	if !ok {return false}
	defer delete(path)
	if os.exists(path) {
		use_file_fallback = true
		return true
	}
	return false
}

// Persists the fallback file once Keychain is denied so later slots and future
// launches stop prompting for Keychain access.
@(private)
activate_file_fallback :: proc() {
	use_file_fallback = true
	path, ok := credentials_file_path()
	if !ok {return}
	defer delete(path)
	store, existed := file_read_store(path)
	defer wipe_file_store(&store)
	changed := !existed
	for slot in Slot {
		cached := keychain_cache[slot]
		target := file_store_slot(&store, slot)
		if len(cached) > 0 && len(target^) == 0 {
			keychain_set_entry(target, cached)
			changed = true
		}
	}
	if changed {_ = file_write_store(path, store)}
}

@(private)
file_load_slot :: proc(slot: Slot, entry: ^string) -> (token: string, found: bool) {
	path, ok := credentials_file_path()
	if !ok {return "", false}
	defer delete(path)
	loaded, have := file_load_at(path, slot)
	if !have {return "", false}
	keychain_set_entry(entry, loaded)
	return loaded, true
}

@(private)
file_save_slot :: proc(slot: Slot, token: string, entry: ^string) -> bool {
	path, ok := credentials_file_path()
	if !ok {return false}
	defer delete(path)
	if !file_save_at(path, slot, token) {return false}
	keychain_set_entry(entry, token)
	return true
}

@(private)
file_clear_slot :: proc(slot: Slot, entry: ^string) -> bool {
	path, ok := credentials_file_path()
	if !ok {return false}
	defer delete(path)
	if !file_clear_at(path, slot) {return false}
	keychain_clear_entry(entry)
	return true
}

keychain_query :: proc(slot: Slot) -> cf.MutableDictionaryRef {
	service := cf.StringCreateWithCString(
		nil,
		SERVICE,
		cf.StringEncoding(cf.StringBuiltInEncodings.UTF8),
	)
	if service == nil {return nil}
	defer cf.Release(cf.TypeRef(service))
	account := cf.StringCreateWithCString(
		nil,
		SLOTS[slot].account,
		cf.StringEncoding(cf.StringBuiltInEncodings.UTF8),
	)
	if account == nil {return nil}
	defer cf.Release(cf.TypeRef(account))
	query := cf.DictionaryCreateMutable(
		nil,
		0,
		&cf.kTypeDictionaryKeyCallBacks,
		&cf.kTypeDictionaryValueCallBacks,
	)
	if query == nil {return nil}
	cf.DictionarySetValue(
		query,
		rawptr(security.kSecClass),
		rawptr(security.kSecClassGenericPassword),
	)
	cf.DictionarySetValue(query, rawptr(security.kSecAttrService), rawptr(service))
	cf.DictionarySetValue(query, rawptr(security.kSecAttrAccount), rawptr(account))
	return query
}

load :: proc(slot: Slot = .Playback) -> (token: string, found: bool) {
	sync.guard(&keychain_mutex)
	entry := &keychain_cache[slot]
	if len(entry^) > 0 {return strings.clone(entry^), true}
	if fallback_active() {return file_load_slot(slot, entry)}
	query := keychain_query(slot)
	if query == nil {return}
	defer cf.Release(cf.TypeRef(query))
	cf.DictionarySetValue(query, rawptr(security.kSecReturnData), rawptr(cf.kBooleanTrue))
	result: cf.TypeRef
	status := security.SecItemCopyMatching(cf.DictionaryRef(query), &result)
	if status == KEYCHAIN_OK {
		if result == nil {return "", false}
		defer cf.Release(result)
		data := cf.DataRef(result)
		length := cf.DataGetLength(data)
		bytes := length > 0 ? ([^]u8)(cf.DataGetBytePtr(data)) : nil
		if bytes == nil {return "", false}
		keychain_set_entry(entry, string(bytes[:length]))
		return strings.clone(entry^), true
	}
	if result != nil {cf.Release(result)}
	if status == KEYCHAIN_MISSING {return "", false}
	activate_file_fallback()
	return file_load_slot(slot, entry)
}

save :: proc(token: string, slot: Slot = .Playback) -> bool {
	if len(token) == 0 || strings.contains(token, "\x00") {return false}
	sync.guard(&keychain_mutex)
	entry := &keychain_cache[slot]
	// A refresh can return the same token; do not ask for write access again.
	if entry^ == token {return true}
	if fallback_active() {return file_save_slot(slot, token, entry)}
	query := keychain_query(slot)
	if query == nil {return false}
	defer cf.Release(cf.TypeRef(query))
	// The synchronous call borrows the caller's bytes instead of making an
	// extra secret copy. Core Foundation must not free that borrowed memory.
	data := cf.DataCreateWithBytesNoCopy(
		nil,
		raw_data(token),
		cf.Index(len(token)),
		cf.kAllocatorNull,
	)
	if data == nil {return false}
	defer cf.Release(cf.TypeRef(data))
	label := cf.StringCreateWithCString(
		nil,
		SLOTS[slot].label,
		cf.StringEncoding(cf.StringBuiltInEncodings.UTF8),
	)
	if label == nil {return false}
	defer cf.Release(cf.TypeRef(label))
	attributes := cf.DictionaryCreateMutable(
		nil,
		0,
		&cf.kTypeDictionaryKeyCallBacks,
		&cf.kTypeDictionaryValueCallBacks,
	)
	if attributes == nil {return false}
	defer cf.Release(cf.TypeRef(attributes))
	cf.DictionarySetValue(attributes, rawptr(security.kSecValueData), rawptr(data))
	cf.DictionarySetValue(attributes, rawptr(security.kSecAttrLabel), rawptr(label))
	status := security.SecItemUpdate(cf.DictionaryRef(query), cf.DictionaryRef(attributes))
	if status == KEYCHAIN_MISSING {
		cf.DictionarySetValue(query, rawptr(security.kSecValueData), rawptr(data))
		cf.DictionarySetValue(query, rawptr(security.kSecAttrLabel), rawptr(label))
		status = security.SecItemAdd(cf.DictionaryRef(query), nil)
	}
	if status == KEYCHAIN_OK {
		keychain_set_entry(entry, token)
		return true
	}
	activate_file_fallback()
	return file_save_slot(slot, token, entry)
}

clear :: proc(slot: Slot = .Playback) -> bool {
	sync.guard(&keychain_mutex)
	entry := &keychain_cache[slot]
	if fallback_active() {return file_clear_slot(slot, entry)}
	query := keychain_query(slot)
	if query == nil {return false}
	defer cf.Release(cf.TypeRef(query))
	status := security.SecItemDelete(cf.DictionaryRef(query))
	if status == KEYCHAIN_OK || status == KEYCHAIN_MISSING {
		keychain_clear_entry(entry)
		return true
	}
	activate_file_fallback()
	return file_clear_slot(slot, entry)
}
