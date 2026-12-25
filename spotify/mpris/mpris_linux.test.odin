#+build linux
package mpris

import "core:testing"

@(test)
vtable_registers_with_sd_bus :: proc(t: ^testing.T) {
	init_vtables()
	bus: ^Sd_Bus
	if sd_bus_default_user(&bus) < 0 {return} 	// headless runner without user bus
	defer _ = sd_bus_flush_close_unref(bus)
	testing.expect(
		t,
		sd_bus_add_object_vtable(bus, nil, MPRIS_PATH, MPRIS_ROOT, &root_vtable[0], nil) >= 0,
	)
	testing.expect(
		t,
		sd_bus_add_object_vtable(bus, nil, MPRIS_PATH, MPRIS_PLAYER, &player_vtable[0], nil) >= 0,
	)
}
