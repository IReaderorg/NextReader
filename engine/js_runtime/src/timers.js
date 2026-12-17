// Kotlin's JS coroutine dispatcher schedules callbacks, including cancellable
// HTTP timeouts. The Rust driver charges each callback as a job.
(() => {
  const pending = new Map();
  const now = Date.now;
  let serial = 0;

  function setTimeout(fn, delay = 0, ...args) {
    if (typeof fn !== 'function') throw TypeError('Expected a callback');
    if (pending.size >= 128) throw RangeError('Too many pending callbacks');
    // No operation can outlive the 60 s runtime ceiling.
    const ms = Math.min(60001, Math.max(0, Math.floor(Number(delay) || 0)));
    const id = ++serial;
    pending.set(id, {id, due: now() + ms, fn, args});
    return id;
  }
  function clearTimeout(id) { pending.delete(id); }
  Object.assign(globalThis, {setTimeout, clearTimeout});

  // Return -1 if idle, 0 after a callback, otherwise milliseconds to wait.
  return () => {
    let next;
    for (const task of pending.values()) {
      if (!next || task.due < next.due) next = task;
    }
    if (!next) return -1;
    const wait = next.due - now();
    if (wait > 0) return Math.min(wait, 60001);
    pending.delete(next.id);
    const {fn, args} = next;
    fn(...args);
    return 0;
  };
})()
