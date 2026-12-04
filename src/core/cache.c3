<*
 Thread safe in-memory LRU cache keyed by string, bounded by a cost budget
 (bytes for buffers, entry counts for parsed archives...).

   LruCache{Archive*} archives;
   archives.init(budget: 2_000_000, on_evict: &close_archive);
*>
module bam::core::lru <Value>;
import std::collections::map, std::thread;

alias EvictFn = fn void(Value value);

struct Node @private
{
	String key;
	Value value;
	sz cost;
	Node* prev;
	Node* next;
}

struct LruCache
{
	HashMap{String, Node*} map;
	Node* head;   // most recently used
	Node* tail;   // least recently used
	sz budget;
	sz used;
	EvictFn on_evict;
	Mutex lock;
	ulong hits;
	ulong misses;
}

fn void LruCache.init(&self, sz budget, EvictFn on_evict = null)
{
	self.map.init(mem);
	self.budget = budget;
	self.on_evict = on_evict;
	(void)self.lock.init();
}

fn void LruCache.free(&self)
{
	self.clear();
	self.map.free();
	self.lock.destroy();
}

fn void LruCache.unlink(&self, Node* n)
{
	if (n.prev)
	{
		n.prev.next = n.next;
	}
	else
	{
		self.head = n.next;
	}
	if (n.next)
	{
		n.next.prev = n.prev;
	}
	else
	{
		self.tail = n.prev;
	}
	n.prev = n.next = null;
}

fn void LruCache.push_front(&self, Node* n)
{
	n.next = self.head;
	n.prev = null;
	if (self.head) self.head.prev = n;
	self.head = n;
	if (!self.tail) self.tail = n;
}

<* Looks a value up and marks it as recently used. *>
fn Value? LruCache.get(&self, String key)
{
	self.lock.lock();
	defer self.lock.unlock();
	Node*? n = self.map.get(key);
	if (catch err = n)
	{
		self.misses++;
		return err~;
	}
	self.hits++;
	self.unlink(n);
	self.push_front(n);
	return n.value;
}

fn bool LruCache.contains(&self, String key)
{
	self.lock.lock();
	defer self.lock.unlock();
	return self.map.has_key(key);
}

<* Inserts or replaces a value, then evicts least recently used entries over budget. *>
fn void LruCache.put(&self, String key, Value value, sz cost)
{
	self.lock.lock();
	defer self.lock.unlock();
	Node*? old = self.map.get(key);
	if (try old)
	{
		self.unlink(old);
		self.used -= old.cost;
		if (self.on_evict && old.value != value) self.on_evict(old.value);
		old.value = value;
		old.cost = cost;
		self.used += cost;
		self.push_front(old);
	}
	else
	{
		Node* n = mem::new(Node, { .key = key.copy(mem), .value = value, .cost = cost });
		self.map.set(n.key, n);
		self.push_front(n);
		self.used += cost;
	}
	self.evict_over_budget();
}

fn void LruCache.evict_over_budget(&self)
{
	// never evict the entry just inserted (the head)
	while (self.used > self.budget && self.tail && self.tail != self.head)
	{
		Node* n = self.tail;
		self.unlink(n);
		self.map.remove(n.key);
		self.used -= n.cost;
		if (self.on_evict) self.on_evict(n.value);
		free(n.key.ptr);
		free(n);
	}
}

fn void LruCache.remove(&self, String key)
{
	self.lock.lock();
	defer self.lock.unlock();
	Node*? n = self.map.get(key);
	if (catch n) return;
	self.unlink(n);
	self.map.remove(key);
	self.used -= n.cost;
	if (self.on_evict) self.on_evict(n.value);
	free(n.key.ptr);
	free(n);
}

fn void LruCache.clear(&self)
{
	self.lock.lock();
	defer self.lock.unlock();
	Node* n = self.head;
	while (n)
	{
		Node* next = n.next;
		if (self.on_evict) self.on_evict(n.value);
		free(n.key.ptr);
		free(n);
		n = next;
	}
	self.head = self.tail = null;
	self.used = 0;
	self.map.clear();
}

fn sz LruCache.len(&self) => self.map.len();
