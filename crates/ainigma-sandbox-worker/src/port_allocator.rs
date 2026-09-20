//! Worker-owned loopback port allocation. One port per running sandbox's declared
//! service; infrastructure may assign disjoint ranges to colocated workers.

use std::collections::BTreeSet;

/// Allocates loopback host ports from the worker-owned reserved range.
#[derive(Debug, Clone)]
pub struct PortAllocator {
    start: u16,
    size: u16,
    allocated: BTreeSet<u16>,
}

impl Default for PortAllocator {
    fn default() -> Self {
        Self::new()
    }
}

impl PortAllocator {
    /// The allocator over the reserved range `40000`–`40099` (100 ports).
    pub fn new() -> Self {
        Self::with_range(
            crate::config::PORT_RANGE_START,
            crate::config::PORT_RANGE_SIZE,
        )
    }

    /// An allocator over an explicit infrastructure-assigned range.
    pub fn with_range(start: u16, size: u16) -> Self {
        Self {
            start,
            size,
            allocated: BTreeSet::new(),
        }
    }

    /// Allocate the lowest free port, or `None` when the range is exhausted.
    pub fn allocate(&mut self) -> Option<u16> {
        let port = (self.start..self.start.saturating_add(self.size))
            .find(|port| !self.allocated.contains(port));
        if let Some(port) = port {
            self.allocated.insert(port);
        }
        port
    }

    /// Claim an explicitly requested port: `true` when it is in range and
    /// free (and becomes allocated), `false` when it is already taken or
    /// outside the range.
    pub fn allocate_specific(&mut self, port: u16) -> bool {
        if (self.start..self.start.saturating_add(self.size)).contains(&port)
            && !self.allocated.contains(&port)
        {
            self.allocated.insert(port);
            true
        } else {
            false
        }
    }

    /// Free a previously allocated port. `false` when the port is not
    /// currently allocated (or outside the range).
    pub fn free(&mut self, port: u16) -> bool {
        self.allocated.remove(&port)
    }

    /// Whether the port is currently allocated.
    pub fn contains(&self, port: u16) -> bool {
        self.allocated.contains(&port)
    }

    /// Number of allocated ports.
    pub fn len(&self) -> usize {
        self.allocated.len()
    }

    /// Whether no ports are allocated.
    pub fn is_empty(&self) -> bool {
        self.allocated.is_empty()
    }

    /// The number of ports in the range.
    pub fn capacity(&self) -> usize {
        self.size as usize
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allocate_exhausts_the_range() {
        let mut allocator = PortAllocator::new();
        assert_eq!(allocator.capacity(), 100);
        for expected in 40000..40100 {
            assert_eq!(allocator.allocate(), Some(expected), "lowest free first");
        }
        assert_eq!(allocator.allocate(), None, "exhausted -> None");
        assert_eq!(allocator.len(), 100);
    }

    #[test]
    fn free_then_reallocate() {
        let mut allocator = PortAllocator::new();
        let first = allocator.allocate().unwrap();
        assert!(allocator.free(first), "free an allocated port");
        assert!(!allocator.contains(first));
        assert_eq!(allocator.allocate(), Some(first), "re-allocated");
        assert!(allocator.free(first), "free the re-allocated port");
        assert!(!allocator.free(first), "double free is false");
    }

    #[test]
    fn no_duplicates_and_contains() {
        let mut allocator = PortAllocator::new();
        let mut seen = Vec::new();
        for _ in 0..100 {
            let port = allocator.allocate().unwrap();
            assert!(!seen.contains(&port), "no duplicates: {port}");
            assert!(allocator.contains(port));
            seen.push(port);
        }
        assert_eq!(
            seen.len(),
            seen.clone()
                .into_iter()
                .collect::<std::collections::HashSet<u16>>()
                .len()
        );
    }

    #[test]
    fn free_rejects_out_of_range_ports() {
        let mut allocator = PortAllocator::new();
        assert!(!allocator.free(1234), "out-of-range free is false");
        assert!(!allocator.free(40100), "above the range is false");
        assert!(!allocator.free(39999), "below the range is false");
    }

    #[test]
    fn custom_range_for_tests() {
        let mut allocator = PortAllocator::with_range(1000, 3);
        assert_eq!(allocator.allocate(), Some(1000));
        assert_eq!(allocator.allocate(), Some(1001));
        assert_eq!(allocator.allocate(), Some(1002));
        assert_eq!(allocator.allocate(), None);
        allocator.free(1001);
        assert_eq!(allocator.allocate(), Some(1001));
    }
}
