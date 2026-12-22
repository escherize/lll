package web

import "testing"

func TestVideoCacheRoundTrip(t *testing.T) {
	if _, ok := CachedVideoKind("issue-cache-test", "missing.mp4"); ok {
		t.Fatalf("expected cache miss for unseen attachment")
	}
	CacheVideoKind("issue-cache-test", "demo.mp4", true)
	CacheVideoKind("issue-cache-test", "fake.mp4", false)

	got, ok := CachedVideoKind("issue-cache-test", "demo.mp4")
	if !ok || !got {
		t.Fatalf("expected cached true for demo.mp4, got (%v, %v)", got, ok)
	}
	got, ok = CachedVideoKind("issue-cache-test", "fake.mp4")
	if !ok || got {
		t.Fatalf("expected cached false for fake.mp4, got (%v, %v)", got, ok)
	}
}
