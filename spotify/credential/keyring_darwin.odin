// Native Keychain access. Refresh tokens never enter process arguments.
package credential

import "core:crypto"
import "core:strings"
import "core:sync"
import cf "core:sys/darwin/CoreFoundation"
import security "core:sys/darwin/Security"

// Startup authorizes playback and library work on separate workers. Without
// this cache every worker read opens another Keychain permission dialog.
KEYCHAIN_OK :: cf.OSStatus(security.errSecSuccess)
KEYCHAIN_MISSING :: cf.OSStatus(security.errSecItemNotFound)

keychain_cache: [Slot]string // owned; empty means no cached credential
keychain_mutex: sync.Mutex

keychain_clear_entry :: proc(entry: ^string) {
	crypto.zero_explicit(raw_data(entry^), len(entry^))
	delete(entry^)
	entry^ = ""
}

keychain_set_entry :: proc(entry: ^string, token: string) {
	keychain_clear_entry(entry)
	entry^ = strings.clone(token)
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
	sync.mutex_lock(&keychain_mutex)
	defer sync.mutex_unlock(&keychain_mutex)
	entry := &keychain_cache[slot]
	if len(entry^) > 0 {return strings.clone(entry^), true}
	query := keychain_query(slot)
	if query == nil {return}
	defer cf.Release(cf.TypeRef(query))
	cf.DictionarySetValue(query, rawptr(security.kSecReturnData), rawptr(cf.kBooleanTrue))
	result: cf.TypeRef
	if security.SecItemCopyMatching(cf.DictionaryRef(query), &result) != KEYCHAIN_OK ||
	   result == nil {return}
	defer cf.Release(result)
	data := cf.DataRef(result)
	length := cf.DataGetLength(data)
	bytes := length > 0 ? ([^]u8)(cf.DataGetBytePtr(data)) : nil
	if bytes == nil {return}
	keychain_set_entry(entry, string(bytes[:length]))
	return strings.clone(entry^), true
}

save :: proc(token: string, slot: Slot = .Playback) -> bool {
	if len(token) == 0 || strings.contains(token, "\x00") {return false}
	sync.mutex_lock(&keychain_mutex)
	defer sync.mutex_unlock(&keychain_mutex)
	entry := &keychain_cache[slot]
	// A refresh can return the same token; do not ask for write access again.
	if entry^ == token {return true}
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
	if status != KEYCHAIN_OK {return false}
	keychain_set_entry(entry, token)
	return true
}

clear :: proc(slot: Slot = .Playback) -> bool {
	sync.mutex_lock(&keychain_mutex)
	defer sync.mutex_unlock(&keychain_mutex)
	entry := &keychain_cache[slot]
	query := keychain_query(slot)
	if query == nil {return false}
	defer cf.Release(cf.TypeRef(query))
	status := security.SecItemDelete(cf.DictionaryRef(query))
	if status != KEYCHAIN_OK && status != KEYCHAIN_MISSING {return false}
	keychain_clear_entry(entry)
	return true
}
