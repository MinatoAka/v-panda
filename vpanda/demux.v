module vpanda

// Demux is the queue of classified incoming frames (see classify_frame):
// responses are taken by call id, events by (sessionId, method). Frames
// that do not match yet stay queued — arrival order is never assumed,
// because another session's events may interleave with a response.

pub struct Demux {
pub mut:
	pending []Frame
}

pub fn (d Demux) len() int {
	return d.pending.len
}

// feed parses one frame text and queues it. Text that is not a valid
// CDP frame is an error and does not pollute the queue.
pub fn (mut d Demux) feed(text string) ! {
	d.pending << classify_frame(text)!
}

// take_response takes (and removes) the response with that id.
pub fn (mut d Demux) take_response(id int) !Frame {
	for i, f in d.pending {
		if f.is_response() && f.response_id() == id {
			d.pending.delete(i)
			return f
		}
	}
	return error('CDP response id ${id} has not arrived (pending: ${d.pending.len} frames)')
}

// take_event takes (and removes) the event with that method on that session.
pub fn (mut d Demux) take_event(session_id string, method string) !Frame {
	for i, f in d.pending {
		if !f.is_response() && f.session_id() == session_id && f.event_method() == method {
			d.pending.delete(i)
			return f
		}
	}
	return error('CDP event ${method} for session ${session_id} has not arrived (pending: ${d.pending.len} frames)')
}
