package web

import "sync"

const maxVideoCacheEntries = 4096

var videoCache = struct {
	mu      sync.RWMutex
	entries map[string]bool
}{
	entries: make(map[string]bool),
}

// CachedVideoKind returns the previously sniffed video flag for one immutable
// stored attachment (issueID + stored filename), if known.
func CachedVideoKind(issueID, filename string) (bool, bool) {
	videoCache.mu.RLock()
	v, ok := videoCache.entries[issueID+"\x00"+filename]
	videoCache.mu.RUnlock()
	return v, ok
}

// CacheVideoKind records the sniffed video flag for one immutable stored
// attachment. Entries are bounded so long-running servers do not grow unbounded.
func CacheVideoKind(issueID, filename string, isVideo bool) {
	videoCache.mu.Lock()
	if len(videoCache.entries) >= maxVideoCacheEntries {
		clear(videoCache.entries)
	}
	videoCache.entries[issueID+"\x00"+filename] = isVideo
	videoCache.mu.Unlock()
}
