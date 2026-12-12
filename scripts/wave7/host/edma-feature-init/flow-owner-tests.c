/* SPDX-License-Identifier: GPL-2.0-only */

struct owned_flow_fixture {
	struct ppe_host_ref host;
	struct ppe_indexed_ref l3, next, public_ip;
};

static struct ppe_flow_fields owned_fields(enum ppe_flow_shape shape)
{
	bool ipv6 = shape == PPE_FLOW_IPV6_3TUPLE || shape == PPE_FLOW_IPV6_5TUPLE;
	bool three = shape == PPE_FLOW_IPV4_3TUPLE || shape == PPE_FLOW_IPV6_3TUPLE;

	return (struct ppe_flow_fields) {
		.shape = shape,
		.protocol = three ? PPE_FLOW_OTHER : PPE_FLOW_TCP,
		.forwarding = PPE_FLOW_ROUTE,
		.address = {ipv6 ? 0x20010db8 : 0xcb007109,
			    ipv6 ? 0x01020304 : 0, ipv6 ? 0x11223344 : 0, ipv6 ? 0x55667788 : 0},
		.host_index_type = true, .source_l3_valid = true,
		.source_port = three ? 0 : 12345, .destination_port = three ? 0 : 443,
		.ip_protocol = three ? 47 : 0, .age = 2,
		.action.route = {.port = 7, .port_valid = true},
		.pmtu = 1492, .pmtu_l3 = true, .vpn = 3,
		.priority = 19, .service_code = 9,
	};
}

static struct owned_flow_fixture prepare_owned_flow(enum ppe_flow_shape shape)
{
	reset_owner();
	struct owned_flow_fixture r = {};
	struct ppe_l3_fields l3 = l3_fields();
	struct ppe_nexthop_fields n = next_fields();
	struct ppe_host_fields host = {
		.shape = (shape == PPE_FLOW_IPV6_3TUPLE || shape == PPE_FLOW_IPV6_5TUPLE) ?
			PPE_HOST_IPV6 : PPE_HOST_IPV4,
		.valid = true,
		.destination_info = 0x1234,
		.address = {0xc0000205},
	};

	if (host.shape == PPE_HOST_IPV6) {
		host.address[0] = 0x20010db8;
		host.address[1] = 0x01020304;
		host.address[2] = 0x11223344;
		host.address[3] = 0x55667788;
	}
	assert(!ppe_host_acquire(&ppe, &host, &r.host));
	assert(!ppe_l3_acquire(&ppe, &l3, NULL, 0, &r.l3));
	assert(!ppe_public_ipv4_acquire(&ppe, 0xc6336409, &r.public_ip));
	assert(!ppe_nexthop_acquire(&ppe, &n, &r.l3, &r.public_ip, &r.next));
	for (unsigned i = 0; i < ROW_COUNT; i++) {
		mmio.flow_tree[i][0] = 0x87654321;
		mmio.flow_tree[i][1] = 0xabcd0006;
		mmio.flow_qos[i][0] = 0x12345678;
		mmio.flow_qos[i][1] = 0xabcdefee;
	}
	return r;
}

static const struct ppe_flow_metadata flow_metadata = {
	.type = PPE_FLOW_QOS_TREE, .identifier = 0xabcdef,
	.wifi_qos = 0x5a, .wifi_qos_valid = true,
};

static int install_owned(const struct owned_flow_fixture *r, const struct ppe_flow_fields *f,
			 struct ppe_owned_flow_ref *ref)
{
	return ppe_owned_flow_install(&ppe, f, &flow_metadata, &r->host, &r->l3, &r->next, ref);
}

static void release_owned_dependencies(struct owned_flow_fixture *r)
{
	assert(!ppe_indexed_release(&ppe, &r->next));
	assert(!ppe_indexed_release(&ppe, &r->l3));
	assert(!ppe_indexed_release(&ppe, &r->public_ip));
	assert(!ppe_host_release(&ppe, &r->host));
	assert(!device.allocations);
}

static void assert_tree_metadata(unsigned index)
{
	assert(mmio.flow_tree[index][0] == 0x5aabcdef);
	assert(mmio.flow_tree[index][1] == 0xabcd0001);
	assert(mmio.flow_qos[index][0] == 0x12345678);
	assert(mmio.flow_qos[index][1] == (0xabcdefee & ~0x3fcU));
}

static void assert_restored_metadata(unsigned index)
{
	assert(mmio.flow_tree[index][0] == 0x87654321);
	assert(mmio.flow_tree[index][1] == 0xabcd0006);
	assert(mmio.flow_qos[index][0] == 0x12345678);
	assert(mmio.flow_qos[index][1] == 0xabcdefee);
}

static void owned_all_shapes(void)
{
	for (unsigned shape = 0; shape < 4; shape++) {
		struct owned_flow_fixture r = prepare_owned_flow(shape);
		struct ppe_flow_fields f = owned_fields(shape);
		struct ppe_owned_flow_ref flow_ref = {}, duplicate = {};
		u16 index, host, l3, nh;

		assert(!ppe_host_index(&ppe, &r.host, &host));
		assert(!ppe_indexed_index(&ppe, &r.l3, PPE_INDEXED_L3_INTERFACE, &l3));
		assert(!ppe_indexed_index(&ppe, &r.next, PPE_INDEXED_NEXTHOP, &nh));
		unsigned submissions = mmio.submissions;
		assert(!install_owned(&r, &f, &flow_ref));
		assert(mmio.submissions == submissions + 2);
		assert(!ppe_owned_flow_index(&ppe, &flow_ref, &index));
		assert(mmio.table[index].used && !(mmio.table[index].data[0] & 1));
		assert_tree_metadata(index);
		assert(((mmio.table[index].data[0] >> 3) & 0x1fff) == host);
		assert(((mmio.table[index].data[0] >> 21) & 0xff) == l3);
		assert((mmio.table[index].data[1] & 0xfff) == nh);
		if (shape >= PPE_FLOW_IPV6_3TUPLE)
			assert(!(index % 2));
		assert(ppe_host_release(&ppe, &r.host) == -EBUSY);
		assert(ppe_indexed_release(&ppe, &r.next) == -EBUSY);
		assert(ppe_indexed_release(&ppe, &r.l3) == -EBUSY);
		assert(ppe_indexed_release(&ppe, &r.public_ip) == -EBUSY);

		/* Forwarding changes aren't a second hardware tuple. */
		f.action.route.port++;
		assert(install_owned(&r, &f, &duplicate) == -EEXIST && !duplicate.serial);
		assert(mmio.submissions == submissions + 2);

		/* Hardware age and documented reserved bits are not policy. */
		mmio.table[index].data[0] ^= 1U << 18;
		mmio.table[index].data[1] |= 1U << 24;
		assert(!ppe_owned_flow_index(&ppe, &flow_ref, &index));
		struct ppe_owned_flow_ref stale = flow_ref;
		assert(!ppe_owned_flow_release(&ppe, &flow_ref));
		assert(!flow_ref.serial && !mmio.table[index].used);
		assert_restored_metadata(index);
		assert(!install_owned(&r, &f, &flow_ref));
		assert(flow_ref.serial != stale.serial);
		assert(ppe_owned_flow_release(&ppe, &stale) == -ESTALE);
		assert(!ppe_owned_flow_release(&ppe, &flow_ref));
		release_owned_dependencies(&r);
	}
	puts("PPE inactive flow: all four shapes, projected indices, duplicate keys and dependency pins");
}

static void owned_collision_and_corruption(void)
{
	struct owned_flow_fixture r = prepare_owned_flow(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_flow_fields f = owned_fields(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_owned_flow_ref a = {}, b = {};
	u16 index;

	assert(!install_owned(&r, &f, &a));
	assert(!ppe_owned_flow_index(&ppe, &a, &index));
	f.address[0] ^= 1;
	assert(install_owned(&r, &f, &b) == -EREMOTEIO && !b.serial);
	assert(!ppe_owned_flow_index(&ppe, &a, &index));
	assert(!ppe_owned_flow_release(&ppe, &a));
	assert(!install_owned(&r, &f, &b));
	assert(!ppe_owned_flow_release(&ppe, &b));
	release_owned_dependencies(&r);

	r = prepare_owned_flow(PPE_FLOW_IPV4_5TUPLE);
	mmio.inserted_but_reject = true;
	assert(install_owned(&r, &f, &a) == -EPROTO && a.serial);
	assert(ppe_owned_flow_resume(&ppe, &a) == -EIO);
	assert(ppe_owned_flow_index(&ppe, &a, &index) == -EIO);
	assert(ppe_host_release(&ppe, &r.host) == -EBUSY);
	assert(ppe_indexed_release(&ppe, &r.next) == -EBUSY);
	a = (struct ppe_owned_flow_ref) {};

	r = prepare_owned_flow(PPE_FLOW_IPV4_5TUPLE);
	assert(!install_owned(&r, &f, &a));
	assert(!ppe_owned_flow_index(&ppe, &a, &index));
	mmio.table[index].data[0] |= 1; /* unexpected activation */
	unsigned submissions = mmio.submissions;
	assert(ppe_owned_flow_release(&ppe, &a) == -EPROTO && a.serial);
	assert(mmio.submissions == submissions + 1); /* verify, never delete */
	assert(mmio.table[index].used);
	assert(ppe_indexed_release(&ppe, &r.next) == -EBUSY);
	puts("PPE inactive flow: hash collision recovery, rejected-but-published row and unexpected activation");
}

static void owned_validation_and_dependency_change(void)
{
	struct owned_flow_fixture r = prepare_owned_flow(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_flow_fields f = owned_fields(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_owned_flow_ref a = {};
	u16 index;
	unsigned submissions = mmio.submissions;

	f.host_index = 1;
	assert(install_owned(&r, &f, &a) == -EINVAL);
	f.host_index = 0;
	f.source_l3 = 1;
	assert(install_owned(&r, &f, &a) == -EINVAL);
	f.source_l3 = 0;
	f.action.route.next_hop = 1;
	assert(install_owned(&r, &f, &a) == -EINVAL);
	f.action.route.next_hop = 0;
	assert(ppe_owned_flow_install(&ppe, &f, &flow_metadata, &r.host, NULL, &r.next, &a) == -EINVAL);
	assert(ppe_owned_flow_install(&ppe, &f, &flow_metadata, &r.host, &r.l3, &r.l3, &a) == -ESTALE);
	assert(mmio.submissions == submissions && !a.serial);

	/* SNAT requires the original retained public IPv4 dependency. */
	struct ppe_nexthop_fields n = next_fields();
	struct ppe_indexed_ref unpinned = {};
	assert(!ppe_nexthop_acquire(&ppe, &n, &r.l3, NULL, &unpinned));
	f.forwarding = PPE_FLOW_SNAT;
	memset(&f.action, 0, sizeof(f.action));
	f.action.nat.translated_port = 1234;
	assert(ppe_owned_flow_install(&ppe, &f, &flow_metadata, &r.host, &r.l3, &unpinned, &a) == -EINVAL);
	assert(!ppe_indexed_release(&ppe, &unpinned));
	assert(!install_owned(&r, &f, &a));
	assert(!ppe_owned_flow_index(&ppe, &a, &index));

	/* Dependency corruption stops projection, but the original
	 * inactive flow can still be definitively retired.
	 */
	mmio.public_ips[0] ^= 1;
	assert(ppe_owned_flow_index(&ppe, &a, &index) == -EPROTO);
	assert(!ppe_owned_flow_release(&ppe, &a));
	assert(!ppe_indexed_release(&ppe, &r.next));
	assert(!ppe_indexed_release(&ppe, &r.l3));
	assert(!ppe_host_release(&ppe, &r.host));
	assert(ppe_indexed_release(&ppe, &r.public_ip) == -EIO);
	puts("PPE inactive flow: no arbitrary dependency indices, SNAT pin requirement and transitive revalidation");
}

static void owned_late_completion_and_reset(void)
{
	struct owned_flow_fixture r = prepare_owned_flow(PPE_FLOW_IPV6_5TUPLE);
	struct ppe_flow_fields f = owned_fields(PPE_FLOW_IPV6_5TUPLE);
	struct ppe_owned_flow_ref a = {}, b = {};
	u16 index;

	mmio.delay = 12;
	unsigned submissions = mmio.submissions;
	assert(install_owned(&r, &f, &a) == -ETIMEDOUT && a.serial);
	assert(install_owned(&r, &f, &b) == -EBUSY && !b.serial);
	assert(ppe_owned_flow_index(&ppe, &a, &index) == -EBUSY);
	assert(ppe_owned_flow_resume(&ppe, &b) == -ESTALE);
	mmio.delay = 0;
	assert(!ppe_owned_flow_resume(&ppe, &a));
	assert(mmio.submissions == submissions + 2);
	assert(!ppe_owned_flow_index(&ppe, &a, &index));
	mmio.fail_reg = WRITE_COMMAND;
	mmio.fail_reg_write = true;
	mmio.fail_reaches_device = true;
	assert(ppe_owned_flow_release(&ppe, &a) == -EIO && a.serial);
	assert(!mmio.table[index].used);
	assert(ppe_indexed_release(&ppe, &r.next) == -EBUSY);
	assert(!ppe_owned_flow_resume(&ppe, &a));
	assert(mmio.submissions == submissions + 4);
	assert(!install_owned(&r, &f, &a));
	struct ppe_owned_flow_ref old = a;

	r = prepare_owned_flow(PPE_FLOW_IPV6_5TUPLE);
	a = (struct ppe_owned_flow_ref) {};
	assert(!install_owned(&r, &f, &a));
	assert(ppe_owned_flow_release(&ppe, &old) == -ESTALE);
	assert(!ppe_owned_flow_release(&ppe, &a));
	release_owned_dependencies(&r);
	puts("PPE inactive flow: delayed original insert, ambiguous delete and generation-scoped reuse");
}

static void owned_access_faults(void)
{
	struct ppe_flow_fields f = owned_fields(PPE_FLOW_IPV6_5TUPLE);
	struct ppe_owned_flow_ref a = {};
	struct owned_flow_fixture r = prepare_owned_flow(f.shape);
	unsigned start = mmio.accesses, install_total, retire_total;

	assert(!install_owned(&r, &f, &a));
	install_total = mmio.accesses - start;
	start = mmio.accesses;
	assert(!ppe_owned_flow_release(&ppe, &a));
	retire_total = mmio.accesses - start;
	release_owned_dependencies(&r);

	for (unsigned mode = 0; mode < 2; mode++)
		for (unsigned i = 0; i < install_total; i++) {
			r = prepare_owned_flow(f.shape);
			unsigned submissions = mmio.submissions;
			a = (struct ppe_owned_flow_ref) {};
			mmio.fail_access = mmio.accesses + i;
			mmio.fail_reaches_device = mode;
			assert(install_owned(&r, &f, &a) == -EIO);
			mmio.fail_access = -1;
			if (!a.serial) {
				assert(mmio.submissions == submissions);
				if (ppe.flow_engine.state == PPE_FLOW_QUARANTINED)
					continue;
				assert(!install_owned(&r, &f, &a));
			} else {
				u16 index = 0xffff;
				assert(ppe_owned_flow_index(&ppe, &a, &index) != 0 && index == 0xffff);
				assert(ppe_indexed_release(&ppe, &r.next) == -EBUSY);
				int ret = ppe_owned_flow_resume(&ppe, &a);
				if (ret) {
					assert(a.serial && (ret == -EIO || ret == -ETIMEDOUT));
					assert(mmio.submissions <= submissions + 2);
					continue;
				}
			}
			assert(mmio.submissions == submissions + 2);
			u16 index;
			assert(!ppe_owned_flow_index(&ppe, &a, &index));
			assert_tree_metadata(index);
			assert(!ppe_owned_flow_release(&ppe, &a));
			assert_restored_metadata(index);
			release_owned_dependencies(&r);
		}

	for (unsigned mode = 0; mode < 2; mode++)
		for (unsigned i = 0; i < retire_total; i++) {
			r = prepare_owned_flow(f.shape);
			a = (struct ppe_owned_flow_ref) {};
			assert(!install_owned(&r, &f, &a));
			u16 index;
			assert(!ppe_owned_flow_index(&ppe, &a, &index));
			unsigned submissions = mmio.submissions;
			mmio.fail_access = mmio.accesses + i;
			mmio.fail_reaches_device = mode;
			assert(ppe_owned_flow_release(&ppe, &a) == -EIO && a.serial);
			mmio.fail_access = -1;
			assert(ppe_indexed_release(&ppe, &r.next) == -EBUSY);
			int ret = ppe_owned_flow_resume(&ppe, &a);
			if (ret) {
				assert(a.serial && (ret == -EIO || ret == -ETIMEDOUT));
				assert(mmio.submissions <= submissions + 2);
				continue;
			}
			assert(!a.serial && mmio.submissions == submissions + 2);
			assert_restored_metadata(index);
			release_owned_dependencies(&r);
		}
	printf("PPE inactive flow: %u install/retire faults, no duplicate commands or premature dependency release\n",
	       2 * (install_total + retire_total));
}

static void owned_metadata_cookie_and_foreign(void)
{
	struct owned_flow_fixture r = prepare_owned_flow(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_flow_fields f = owned_fields(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_owned_flow_ref a = {};
	struct ppe_flow_metadata meta = {
		.type = PPE_FLOW_QOS_COOKIE, .identifier = 0x10000,
		.wifi_qos = 0x34, .wifi_qos_valid = true,
	};
	u16 index;
	unsigned accesses = mmio.accesses;

	assert(ppe_owned_flow_install(&ppe, &f, &meta, &r.host, &r.l3, &r.next, &a) == -ERANGE);
	assert(!a.serial && mmio.accesses == accesses);
	meta.identifier = 0xbeef;
	assert(!ppe_owned_flow_install(&ppe, &f, &meta, &r.host, &r.l3, &r.next, &a));
	assert(!ppe_owned_flow_index(&ppe, &a, &index));
	assert(mmio.flow_tree[index][0] == 0x3400beef);
	assert(mmio.flow_tree[index][1] == 0xabcd0003);
	mmio.flow_tree[index][1] ^= 0x80000000;
	mmio.flow_qos[index][1] ^= 0x40000000;
	assert(!ppe_owned_flow_release(&ppe, &a));
	assert(mmio.flow_tree[index][0] == 0x87654321);
	assert(mmio.flow_tree[index][1] == (0xabcd0006 ^ 0x80000000));
	assert(mmio.flow_qos[index][1] == (0xabcdefee ^ 0x40000000));

	assert(!install_owned(&r, &f, &a));
	assert(!ppe_owned_flow_index(&ppe, &a, &index));
	mmio.flow_tree[index][0] ^= 1;
	unsigned writes = mmio.writes;
	assert(ppe_owned_flow_index(&ppe, &a, &index) == -EPROTO);
	assert(ppe_owned_flow_release(&ppe, &a) == -EIO);
	assert(mmio.writes == writes && a.serial);
	assert(ppe_indexed_release(&ppe, &r.next) == -EBUSY);
	puts("PPE auxiliary metadata: cookie range, reserved-bit restoration, foreign-row retention");
}

static void flow_owner_tests(void)
{
	owned_all_shapes();
	owned_collision_and_corruption();
	owned_validation_and_dependency_change();
	owned_late_completion_and_reset();
	owned_access_faults();
	owned_metadata_cookie_and_foreign();
}
