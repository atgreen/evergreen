// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Opt-in parallel work inside a stop. All mutators must already be parked.
//! The marker shares immutable heap views, never writable Lisp pointers.
//! Sweeping starts only after every marker has joined.

use super::{
    ConsSpace, PER_CARD,
    grove::Marks,
    objects::{AddressSet, Objects},
};
use std::sync::{
    Condvar, Mutex,
    atomic::{AtomicBool, Ordering::Relaxed},
};

const PACKET: usize = 512;
const MIN_WORK: usize = 32 * 1024;

pub(super) fn workers(size: usize) -> usize {
    if size < MIN_WORK || cfg!(target_family = "wasm") {
        return 1;
    }
    static COUNT: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
    *COUNT.get_or_init(|| {
        std::env::var("EGCL_GC_WORKERS")
            .ok()
            .and_then(|s| s.parse::<usize>().ok())
            .unwrap_or(1)
            .clamp(1, 16)
    })
}

#[derive(Default)]
struct State {
    packets: Vec<Vec<usize>>,
    active: usize,
}

#[derive(Default)]
struct Queue {
    state: Mutex<State>,
    wake: Condvar,
}

// A worker may generate more packets until it releases this guard. The
// last active worker wakes idle threads even if unwinding on a bad root.
struct Active<'a>(&'a Queue);
impl Drop for Active<'_> {
    fn drop(&mut self) {
        let mut state = self.0.state.lock().unwrap();
        state.active -= 1;
        if state.active == 0 {
            self.0.wake.notify_all();
        }
    }
}

impl Queue {
    fn take(&self) -> Option<(Active<'_>, Vec<usize>)> {
        let mut state = self
            .wake
            .wait_while(self.state.lock().unwrap(), |s| {
                s.active > 0 && s.packets.is_empty()
            })
            .unwrap();
        let work = state.packets.pop()?;
        state.active += 1;
        Some((Active(self), work))
    }

    fn share(&self, work: &mut Vec<usize>) {
        if work.len() >= PACKET * 2 {
            let packet = work.split_off(work.len() - PACKET);
            self.state.lock().unwrap().packets.push(packet);
            self.wake.notify_one();
        }
    }
}

struct Marker<'a> {
    heap: &'a ConsSpace,
    queue: Queue,
    young: Vec<AtomicBool>,
    old: Vec<AtomicBool>,
    owners: Vec<AtomicBool>,
    // Young variable-sized objects and unindexed closures have no shared
    // dense ordinal. Claim them under short, address-sharded locks.
    other: [Mutex<AddressSet>; 32],
}

impl Marker<'_> {
    fn run(&self) {
        let h = self.heap;
        while let Some((_active, mut work)) = self.queue.take() {
            while let Some(v) = work.pop() {
                if v & 1 == 0 {
                    continue;
                }
                let pair = if let Some(i) = h.nursery(v) {
                    if self.young[i].swap(true, Relaxed) {
                        continue;
                    }
                    &h.young[i]
                } else if let Some(i) = h.tenured(v) {
                    if self.old[i].swap(true, Relaxed) {
                        continue;
                    }
                    h.old_pair(i)
                } else {
                    if !Objects::object_tag(v) {
                        continue;
                    }
                    if let Some(&i) = h.objects.old.index.get(&v) {
                        if self.owners[i].swap(true, Relaxed) {
                            continue;
                        }
                    } else {
                        let mut shard = self.other[(v >> 4) % self.other.len()].lock().unwrap();
                        if !shard.insert(v) {
                            continue;
                        }
                        if h.objects.view(v).is_none() {
                            shard.remove(&v);
                            continue;
                        }
                    }
                    let obj = h.objects.view(v).expect("claimed heap object");
                    for child in super::grove::references(obj.fields()) {
                        work.push(child);
                        self.queue.share(&mut work);
                    }
                    continue;
                };
                let (a, d) = pair.words();
                work.extend([a, d]);
                self.queue.share(&mut work);
            }
        }
    }
}

impl ConsSpace {
    pub(super) fn parallel_trace(&self, roots: &[usize], count: usize) -> (Marks, usize) {
        let flags = |n| (0..n).map(|_| AtomicBool::new(false)).collect();
        let marker = Marker {
            heap: self,
            queue: Queue::default(),
            young: flags(self.next),
            old: flags(self.occupied.len()),
            owners: flags(self.objects.old.owners.len()),
            other: Default::default(),
        };
        marker
            .queue
            .state
            .lock()
            .unwrap()
            .packets
            .extend(roots.chunks(PACKET).map(<[usize]>::to_vec));
        std::thread::scope(|scope| {
            for _ in 1..count {
                if std::thread::Builder::new()
                    .spawn_scoped(scope, || marker.run())
                    .is_err()
                {
                    break;
                }
            }
            marker.run();
        });
        let needed = marker.young[..self.survivors]
            .iter()
            .filter(|bit| bit.load(Relaxed))
            .count();
        let mut objects = AddressSet::default();
        for shard in marker.other {
            objects.extend(shard.into_inner().unwrap());
        }
        for (i, live) in marker.owners.into_iter().enumerate() {
            if live.into_inner() {
                objects.insert(self.objects.old.owners[i].tagged());
            }
        }
        (
            Marks {
                objects,
                marked: marker.old.into_iter().map(AtomicBool::into_inner).collect(),
            },
            needed,
        )
    }

    pub(super) fn parallel_sweep_conses(&mut self, marked: &[bool], count: usize) {
        // Only the owner of a chunk writes its occupancy and free list.
        // Reads of young_reference and old_pair do not inspect occupancy.
        let mut occupied = std::mem::take(&mut self.occupied);
        let size = occupied.len().div_ceil(count).next_multiple_of(PER_CARD);
        let heap = &*self;
        let freed = chunks(&mut occupied, size, |base, cells| {
            let mut free = Vec::new();
            for (offset, used) in cells.iter_mut().enumerate() {
                let i = base + offset;
                if marked[i] {
                    let (a, d) = heap.old_pair(i).words();
                    if heap.young_reference(a) || heap.young_reference(d) {
                        heap.cards[i / PER_CARD].store(1, Relaxed);
                    }
                } else if *used {
                    *used = false;
                    free.push(i);
                }
            }
            free
        });
        self.occupied = occupied;
        for part in freed {
            self.free.extend(part);
        }
    }
}

// Return results in address order even if thread creation fails. An
// unstarted chunk is processed by the coordinator before joining.
pub(super) fn chunks<T: Send, R: Send>(
    values: &mut [T],
    size: usize,
    f: impl Fn(usize, &mut [T]) -> R + Sync,
) -> Vec<R> {
    let groups: Vec<_> = values
        .chunks_mut(size)
        .map(|part| Mutex::new(Some(part)))
        .collect();
    let run = |i: usize| f(i * size, groups[i].lock().unwrap().take().unwrap());
    std::thread::scope(|scope| {
        let mut jobs = Vec::new();
        for i in 1..groups.len() {
            let run = &run;
            let job = std::thread::Builder::new().spawn_scoped(scope, move || run(i));
            jobs.push(job.map_err(|_| run(i)));
        }
        let mut results = vec![run(0)];
        results.extend(jobs.into_iter().map(|job| match job {
            Ok(handle) => handle.join().expect("paused sweep"),
            Err(result) => result,
        }));
        results
    })
}

#[cfg(all(test, not(target_family = "wasm")))]
mod tests {
    use super::*;

    #[test]
    fn shared_cycles_and_survivor_preflight_match_serial() {
        let mut h = ConsSpace::new(10000);
        let root = h.vector(8192, 0).unwrap();
        for i in 0..8192 {
            let pair = h.cons(i * 2, root).unwrap();
            assert!(h.store_element(root, i, pair));
        }
        let mut roots = [root];
        for _ in 0..2 {
            h.collect(&mut roots, false).unwrap();
        }
        let child = h.cons(roots[0], roots[0]).unwrap();
        let mut roots = [roots[0], child];
        h.collect(&mut roots, false).unwrap();
        let fresh = h.vector(100, roots[1]).unwrap();
        assert!(h.store_element(roots[0], 0, fresh));
        let mut exact = Marks::new(h.occupied.len());
        let needed = h.trace(&roots, &mut exact);
        assert_eq!(needed, 1);
        for n in [2, 4, 8] {
            let (marks, reserve) = h.parallel_trace(&roots, n);
            assert_eq!(needed, reserve);
            assert_eq!(marks.objects, exact.objects);
            assert_eq!(marks.marked, exact.marked);
        }
        h.parallel_sweep_conses(&exact.marked, 4);
        assert_eq!(h.free.len(), 1);
        assert!(!h.occupied[h.free[0]]);
    }

    #[test]
    fn old_owner_order_and_live_keys_survive_mixed_sweep() {
        let mut h = ConsSpace::new(32);
        let mut roots: Vec<_> = (0..MIN_WORK + 10)
            .map(|i| h.vector(1, 2 * i).unwrap())
            .collect();
        h.collect(&mut roots, false).unwrap();
        h.collect(&mut roots, false).unwrap();
        let mut keep: Vec<_> = roots
            .iter()
            .enumerate()
            .filter(|(i, _)| i % 3 != 2)
            .map(|(_, &v)| v)
            .collect();
        h.collect(&mut keep, true).unwrap();
        for (i, &key) in keep.iter().enumerate() {
            assert_eq!(h.element(key, 0), Some(2 * (i + i / 2)));
            assert!(h.objects.old.index.contains_key(&key));
        }
        for (i, &key) in roots.iter().enumerate() {
            assert_eq!(h.objects.old.index.contains_key(&key), i % 3 != 2);
        }
        let seq = h
            .objects
            .old
            .owners
            .iter()
            .map(|obj| obj.tagged())
            .collect::<Vec<_>>();
        for (i, key) in seq.iter().enumerate() {
            assert_eq!(h.objects.old.index.get(key), Some(&i));
        }
        let expected = if keep.first() == seq.first() {
            keep
        } else {
            keep.into_iter().rev().collect()
        };
        assert_eq!(seq, expected);
    }
}
