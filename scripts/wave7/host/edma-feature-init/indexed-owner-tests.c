/* SPDX-License-Identifier: GPL-2.0-only */

static struct ppe_nexthop_fields next_fields(void)
{
	return (struct ppe_nexthop_fields) {
		.type = PPE_NEXTHOP_PORT, .destination = 0xa5,
		.ip_to_me = true,
		.stag_format = true, .svid = 0xabc, .ctag_format = true, .cvid = 0xdef,
		.mac = {0x02, 0x11, 0x22, 0x33, 0x44, 0x55},
		.dnat_ipv4 = 0xc0a80109,
	};
}

static const u32 next_before[] = {0x00100201, 0xdeadbeef, 0x01020304, 0x76543210};
static const u32 next_port[] = {0xd5e6014b, 0x44551def, 0x02112233, 0xc0a80109};
static const u32 next_vsi[] = {0xd5e6006e, 0x44550def, 0x02112233, 0xc0a80109};

static struct ppe_indexed_ref default_l3;

static void reset_indexed(void)
{
	reset_owner();
	default_l3 = (struct ppe_indexed_ref) {};
	const struct ppe_l3_fields f = { .mtu = 1500, .mru = 1500 };

	assert(!ppe_l3_acquire(&ppe, &f, NULL, 0, &default_l3));
}

static int acquire_next(const struct ppe_nexthop_fields *fields,
			const struct ppe_indexed_ref *public_ipv4,
			struct ppe_indexed_ref *ref)
{
	return ppe_nexthop_acquire(&ppe, fields, &default_l3, public_ipv4, ref);
}

static void release_default_l3(void)
{
	assert(!ppe_indexed_release(&ppe, &default_l3));
	assert(!device.allocations);
}

static void indexed_sharing_and_pins(void)
{
	reset_indexed();
	struct ppe_indexed_ref first = {}, public = {}, a = {}, b = {};
	struct ppe_nexthop_fields f = next_fields();
	u16 index, other;
	unsigned writes;

	mmio.public_ips[0] = 0x11223344;
	mmio.public_ips[1] = 0x55667788;
	memcpy(mmio.next_hops[0], next_before, sizeof(next_before));
	assert(!ppe_public_ipv4_acquire(&ppe, 0xc0000201, &first));
	assert(!ppe_public_ipv4_acquire(&ppe, 0xcb0071fe, &public));
	assert(!ppe_indexed_index(&ppe, &public, PPE_INDEXED_PUBLIC_IPV4, &index));
	assert(index == 1 && mmio.public_ips[1] == 0xcb0071fe);
	assert(!acquire_next(&f, &public, &a));
	assert(!ppe_indexed_index(&ppe, &a, PPE_INDEXED_NEXTHOP, &index) && index == 0);
	assert(!memcmp(mmio.next_hops[0], next_port, sizeof(next_port)));
	assert(ppe_indexed_index(&ppe, &a, PPE_INDEXED_PUBLIC_IPV4, &other) == -ESTALE);
	assert(ppe_indexed_release(&ppe, &public) == -EBUSY && public.serial);

	writes = mmio.writes;
	assert(!acquire_next(&f, &public, &b));
	assert(!ppe_indexed_index(&ppe, &b, PPE_INDEXED_NEXTHOP, &other) && other == index);
	assert(mmio.writes == writes && a.serial != b.serial);
	struct ppe_indexed_ref stale = a;
	assert(!ppe_indexed_release(&ppe, &a) && mmio.writes == writes);
	assert(ppe_indexed_release(&ppe, &stale) == -ESTALE);
	assert(ppe_indexed_release(&ppe, &public) == -EBUSY);
	assert(!ppe_indexed_release(&ppe, &b));
	assert(!memcmp(mmio.next_hops[0], next_before, sizeof(next_before)));
	assert(!ppe_indexed_release(&ppe, &public) && mmio.public_ips[1] == 0x55667788);
	assert(!ppe_indexed_release(&ppe, &first) && mmio.public_ips[0] == 0x11223344);
	release_default_l3();
	puts("PPE direct owner: shared next hop retains exact public-IP dependency and restores both rows");
}

static void indexed_masks_and_foreign(void)
{
	reset_indexed();
	struct ppe_nexthop_fields f = next_fields();
	struct ppe_indexed_ref a = {}, b = {};
	u16 index;

	f.type = PPE_NEXTHOP_VSI;
	f.destination = 0x37;
	memcpy(mmio.next_hops[0], next_before, sizeof(next_before));
	mmio.next_hops[0][0] = (next_before[0] & ~1U) | 0x180;
	assert(!acquire_next(&f, NULL, &a));
	assert(mmio.next_hops[0][0] == (next_vsi[0] | 0x180));
	assert(!memcmp(mmio.next_hops[0] + 1, next_vsi + 1, 3 * sizeof(u32)));
	/* Hardware-reserved bits in a VSI baseline are unowned. */
	mmio.next_hops[0][0] ^= 0x100;
	assert(!ppe_indexed_release(&ppe, &a));
	assert(mmio.next_hops[0][0] == ((next_before[0] & ~1U) | 0x80));
	assert(!memcmp(mmio.next_hops[0] + 1, next_before + 1, 3 * sizeof(u32)));

	reset_indexed();
	memcpy(mmio.next_hops[0], next_before, sizeof(next_before));
	assert(!acquire_next(&f, NULL, &a));
	/* These bits belonged to the original port baseline. An external
	 * change cannot be restored by silently overwriting it.
	 */
	mmio.next_hops[0][0] ^= 0x100;
	assert(ppe_indexed_release(&ppe, &a) == -EPROTO && a.serial);
	assert(ppe_indexed_index(&ppe, &a, PPE_INDEXED_NEXTHOP, &index) == -EIO);
	f.destination++;
	assert(!acquire_next(&f, NULL, &b));
	assert(!ppe_indexed_index(&ppe, &b, PPE_INDEXED_NEXTHOP, &index) && index == 1);
	assert(!ppe_indexed_release(&ppe, &b));
	puts("PPE direct owner: masked restoration and isolated foreign-row quarantine");
}

static void indexed_capacity(void)
{
	reset_indexed();
	struct ppe_indexed_ref refs[16] = {}, extra = {};
	u16 index;

	for (unsigned i = 0; i < 16; i++) {
		assert(!ppe_public_ipv4_acquire(&ppe, 0xc0000200 + i, &refs[i]));
		assert(!ppe_indexed_index(&ppe, &refs[i], PPE_INDEXED_PUBLIC_IPV4, &index));
		assert(index == i && mmio.public_ips[i] == 0xc0000200 + i);
	}
	unsigned writes = mmio.writes;
	assert(ppe_public_ipv4_acquire(&ppe, 0xcb007101, &extra) == -ENOSPC);
	assert(!extra.serial && mmio.writes == writes);
	struct ppe_indexed_ref old = refs[7];
	assert(!ppe_indexed_release(&ppe, &refs[7]));
	assert(!ppe_public_ipv4_acquire(&ppe, 0xcb007101, &extra));
	assert(!ppe_indexed_index(&ppe, &extra, PPE_INDEXED_PUBLIC_IPV4, &index) && index == 7);
	assert(ppe_indexed_release(&ppe, &old) == -ESTALE);
	struct ppe_nexthop_fields f = next_fields();
	assert(acquire_next(&f, &old, &refs[7]) == -ESTALE);
	for (unsigned i = 0; i < 16; i++)
		if (i != 7)
			assert(!ppe_indexed_release(&ppe, &refs[i]));
	assert(!ppe_indexed_release(&ppe, &extra));
	release_default_l3();
	puts("PPE direct owner: full public-IP capacity and exact slot reuse");
}

static void indexed_prepare_fault_case(struct ppe_indexed_ref *public)
{
	reset_indexed();
	memcpy(mmio.next_hops[0], next_before, sizeof(next_before));
	assert(!ppe_public_ipv4_acquire(&ppe, 0xc0000201, public));
}

static void indexed_access_faults(void)
{
	struct ppe_nexthop_fields f = next_fields();
	struct ppe_indexed_ref public = {}, a = {};
	unsigned start, install_total, restore_total;

	indexed_prepare_fault_case(&public);
	start = mmio.accesses;
	assert(!acquire_next(&f, &public, &a));
	install_total = mmio.accesses - start;
	start = mmio.accesses;
	assert(!ppe_indexed_release(&ppe, &a));
	restore_total = mmio.accesses - start;
	assert(!ppe_indexed_release(&ppe, &public));

	for (unsigned mode = 0; mode < 2; mode++)
		for (unsigned i = 0; i < install_total; i++) {
			indexed_prepare_fault_case(&public);
			mmio.fail_access = mmio.accesses + i;
			mmio.fail_reaches_device = mode;
			assert(acquire_next(&f, &public, &a) == -EIO);
			mmio.fail_access = -1;
			if (a.serial) {
				u16 index;
				assert(ppe_indexed_index(&ppe, &a, PPE_INDEXED_NEXTHOP, &index) != 0);
				assert(ppe_indexed_release(&ppe, &public) == -EBUSY);
				assert(!ppe_indexed_resume(&ppe, &a));
			} else {
				assert(!memcmp(mmio.next_hops[0], next_before, sizeof(next_before)));
				assert(!acquire_next(&f, &public, &a));
			}
			assert(mmio.next_hops[0][0] == next_port[0]);
			assert(mmio.next_hops[0][1] == (next_port[1] & ~0x1000U));
			assert(!ppe_indexed_release(&ppe, &a));
			assert(!memcmp(mmio.next_hops[0], next_before, sizeof(next_before)));
			assert(!ppe_indexed_release(&ppe, &public));
		}

	for (unsigned mode = 0; mode < 2; mode++)
		for (unsigned i = 0; i < restore_total; i++) {
			indexed_prepare_fault_case(&public);
			assert(!acquire_next(&f, &public, &a));
			mmio.fail_access = mmio.accesses + i;
			mmio.fail_reaches_device = mode;
			assert(ppe_indexed_release(&ppe, &a) == -EIO);
			assert(a.serial);
			mmio.fail_access = -1;
			assert(ppe_indexed_release(&ppe, &public) == -EBUSY);
			int ret = ppe_indexed_resume(&ppe, &a);
			if (ret == -ESTALE)
				ret = ppe_indexed_release(&ppe, &a);
			assert(!ret && !a.serial);
			assert(!memcmp(mmio.next_hops[0], next_before, sizeof(next_before)));
			assert(!ppe_indexed_release(&ppe, &public));
		}
	printf("PPE direct owner: %u install/restore access failures, exact recovery\n",
	       2 * (install_total + restore_total));
}

static void indexed_initial_and_partial_foreign(void)
{
	reset_owner();
	struct ppe_indexed_ref a = {}, b = {};
	struct ppe_nexthop_fields f = next_fields();
	const struct ppe_l3_fields l3 = { .mtu = 1500 };

	mmio.table[7].used = true;
	mmio.table[7].data[0] = 1;
	assert(ppe_l3_acquire(&ppe, &l3, NULL, 0, &a) == -EEXIST);
	assert(!a.serial && !mmio.writes);

	reset_indexed();
	memcpy(mmio.next_hops[0], next_before, sizeof(next_before));
	mmio.fail_reg = 0x260004;
	mmio.fail_reg_write = true;
	assert(acquire_next(&f, NULL, &a) == -EIO && a.serial);
	mmio.next_hops[0][0] ^= 0x80000000;
	unsigned writes = mmio.writes;
	assert(ppe_indexed_resume(&ppe, &a) == -EPROTO);
	assert(mmio.writes == writes && a.serial);
	f.destination++;
	assert(!acquire_next(&f, NULL, &b));
	assert(!ppe_indexed_release(&ppe, &b));
	puts("PPE direct owner: no foreign-flow adoption or overwrite after partial publication");
}

static void indexed_next_capacity_and_formats(void)
{
	reset_indexed();
	struct ppe_indexed_ref refs[768] = {}, extra = {};
	struct ppe_nexthop_fields f = next_fields();
	u16 index;

	f.stag_format = false;
	f.ctag_format = false;
	for (unsigned i = 0; i < 768; i++) {
		f.dnat_ipv4 = 0xc0000200 + i;
		assert(!acquire_next(&f, NULL, &refs[i]));
		assert(!ppe_indexed_index(&ppe, &refs[i], PPE_INDEXED_NEXTHOP, &index));
		assert(index == i);
		assert(mmio.next_hops[i][0] == (next_port[0] & ~((1U << 18) | (1U << 31))));
		assert(mmio.next_hops[i][1] == (next_port[1] & ~0x1000U));
		assert(mmio.next_hops[i][3] == f.dnat_ipv4);
	}
	f.dnat_ipv4++;
	unsigned writes = mmio.writes;
	assert(acquire_next(&f, NULL, &extra) == -ENOSPC);
	assert(!extra.serial && mmio.writes == writes);
	struct ppe_indexed_ref stale = refs[321];
	assert(!ppe_indexed_release(&ppe, &refs[321]));
	assert(!acquire_next(&f, NULL, &extra));
	assert(!ppe_indexed_index(&ppe, &extra, PPE_INDEXED_NEXTHOP, &index) && index == 321);
	assert(ppe_indexed_release(&ppe, &stale) == -ESTALE);
	for (unsigned i = 0; i < 768; i++)
		if (i != 321)
			assert(!ppe_indexed_release(&ppe, &refs[i]));
	assert(!ppe_indexed_release(&ppe, &extra));
	release_default_l3();
	puts("PPE direct owner: all 768 next-hop slots, format/VID independence and slot reuse");
}

static void indexed_generation_and_dependency_change(void)
{
	reset_indexed();
	struct ppe_indexed_ref ip = {}, nh = {}, fresh = {};
	struct ppe_nexthop_fields f = next_fields();
	u16 index;

	assert(!ppe_public_ipv4_acquire(&ppe, 0xcb007101, &ip));
	assert(!acquire_next(&f, &ip, &nh));
	mmio.public_ips[0] ^= 1;
	assert(ppe_indexed_index(&ppe, &nh, PPE_INDEXED_NEXTHOP, &index) == -EPROTO);
	assert(ppe_indexed_index(&ppe, &ip, PPE_INDEXED_PUBLIC_IPV4, &index) == -EIO);
	assert(acquire_next(&f, &ip, &fresh) == -EIO);
	assert(!fresh.serial);
	assert(!ppe_indexed_release(&ppe, &nh));
	assert(ppe_indexed_release(&ppe, &ip) == -EIO);

	struct ppe_indexed_ref stale = ip;
	reset_indexed();
	assert(!ppe_public_ipv4_acquire(&ppe, 0xcb007101, &fresh));
	assert(ppe_indexed_release(&ppe, &stale) == -ESTALE);
	assert(!ppe_indexed_release(&ppe, &fresh));
	puts("PPE direct owner: dependency readback and original reset generation");
}

/* L3_OWNER_TESTS */

static void indexed_owner_tests(void)
{
	l3_owner_tests();
	indexed_sharing_and_pins();
	indexed_masks_and_foreign();
	indexed_capacity();
	indexed_next_capacity_and_formats();
	indexed_generation_and_dependency_change();
	indexed_access_faults();
	indexed_initial_and_partial_foreign();
}
