package oauth

import "core:crypto"
import http "core:http/server"
import "core:nbio"
import "core:sync"
import "core:time"

Wait_Result :: enum {
	Bind_Failed,
	Timed_Out,
	Denied,
	Authorized,
	Cancelled,
}

@(private)
Loopback :: struct {
	server:         http.Server,
	handlers:       [1]http.Handler,
	expected_state: string,
	cancel:         ^bool,
	deadline:       time.Time,
	timer:          ^nbio.Operation,
	code:           string,
	result:         Wait_Result,
	done:           bool,
}

// Browser approval owns the listener and one-use secrets. Grant persistence
// and the decision to start an interactive flow belong to the caller.
authorize :: proc(
	grant: Grant,
	kind: Prompt,
	cancel: ^bool = nil,
) -> (
	tokens: Tokens,
	browser: Wait_Result,
	result: Token_Result,
) {
	if cancel != nil && sync.atomic_load(cancel) {return {}, .Cancelled, .Network_Error}
	loopback: Loopback
	if !listen_loopback(&loopback, int(grant.port)) {return {}, .Bind_Failed, .Network_Error}
	defer http.server_destroy(&loopback.server)

	flow := begin(grant)
	defer {
		publish_prompt(kind, "")
		crypto.zero_explicit(raw_data(flow.verifier), len(flow.verifier))
		delete(flow.verifier)
		delete(flow.state)
		delete(flow.url)
	}
	publish_prompt(kind, flow.url)

	code: string
	code, browser = wait_for_code(&loopback, flow.state, cancel)
	if browser != .Authorized {return}
	defer {crypto.zero_explicit(raw_data(code), len(code)); delete(code)}
	tokens, result = exchange_code(code, flow.verifier, grant)
	return
}

@(private)
listen_loopback :: proc(loopback: ^Loopback, port: int) -> bool {
	loopback.handlers = {http.handler(loopback, handle_callback)}
	loopback.server = http.server_make(
		{
			address = http.IP4_Loopback,
			port = port,
			thread_count = 1,
			handlers = loopback.handlers[:],
		},
	)
	return http.listen(&loopback.server) == nil
}

// Only localhost is bound. core:http/server enforces request size and phase
// timeouts, while a ten-minute deadline and cancel check keep abandoned or
// hostile redirects from hanging sign-in indefinitely.
@(private)
wait_for_code :: proc(
	loopback: ^Loopback,
	state: string,
	cancel: ^bool = nil,
	timeout := time.Duration(10 * time.Minute),
) -> (
	code: string,
	result: Wait_Result,
) {
	if cancel != nil && sync.atomic_load(cancel) {return "", .Cancelled}
	loopback.expected_state = state
	loopback.cancel = cancel
	loopback.deadline = time.time_add(time.now(), timeout)
	loopback.result = .Timed_Out
	loopback.timer = nbio.timeout_poly(50 * time.Millisecond, loopback, on_poll)
	defer if loopback.timer != nil {
		nbio.remove(loopback.timer)
		loopback.timer = nil
	}
	_ = http.serve(&loopback.server)
	return loopback.code, loopback.result
}

@(private = "file")
finish :: proc(loopback: ^Loopback, result: Wait_Result, code := "") {
	loopback.done = true
	loopback.result = result
	loopback.code = code
	if loopback.timer != nil {
		nbio.remove(loopback.timer)
		loopback.timer = nil
	}
	http.shutdown(&loopback.server)
}

@(private = "file")
on_poll :: proc(_: ^nbio.Operation, loopback: ^Loopback) {
	loopback.timer = nil
	if loopback.done {return}
	if loopback.cancel != nil && sync.atomic_load(loopback.cancel) {
		finish(loopback, .Cancelled)
		return
	}
	if time.diff(time.now(), loopback.deadline) <= 0 {
		finish(loopback, .Timed_Out)
		return
	}
	loopback.timer = nbio.timeout_poly(50 * time.Millisecond, loopback, on_poll)
}

@(private = "file")
handle_callback :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	loopback := (^Loopback)(user_data)
	found: string
	outcome: Callback = .Ignored
	if ctx.req.line.method == .Get {
		found, outcome = parse_callback(ctx.req.line.target, loopback.expected_state)
	}
	body := "Sign-in was not accepted. Return to spoti."
	if outcome == .Authorized {body = "Sign-in complete. Return to spoti."}
	_ = http.headers_set(&ctx.res.headers, .Cache_Control, "no-store")
	_ = http.headers_set(&ctx.res.headers, .Connection, "close")
	http.respond_plain(ctx, body)

	if loopback.done {
		delete(found)
		return
	}
	switch outcome {
	case .Authorized:
		finish(loopback, .Authorized, found)
	case .Denied:
		finish(loopback, .Denied)
	case .Rejected, .Ignored:
	}
}
