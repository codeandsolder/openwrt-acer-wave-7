/* SPDX-License-Identifier: GPL-2.0-only */

static const u8 router_mac[] = {0x02, 0x11, 0x22, 0x33, 0x44, 0x55};
static const u8 second_mac[] = {0x02, 0x22, 0x33, 0x44, 0x55, 0x66};
static const u32 ingress_before[] = {0x12345678, 0x76543210, 0xbeef1357};
static const u32 egress_before[] = {0xabcdef01, 0x11223344, 0xface0088};
static const u32 ingress_golden[] = {0xf17505dc, 0x16ab7866, 0x0000c578};
static const u32 egress_golden[] = {0x22334455, 0xabc10211, 0x00000157};

static struct ppe_l3_fields l3_fields(void)
{
	return (struct ppe_l3_fields) {
		.mru = 1500, .mtu = 1492, .ipv6_mru = 1450, .ipv6_mtu = 1400,
		.pppoe_session = 0xabc1, .mac = {0x02,0x11,0x22,0x33,0x44,0x55},
		.ttl_exceed_command = 2, .udp_zero_checksum_command = 3,
		.vpn = 0x1b, .tunnel_id = 0x55, .ttl_decrement_bypass = true,
		.ipv4_route = true, .ipv6_route = true, .icmp_trigger = true,
		.ttl_exceed_deaccelerate = true, .ingress_pppoe = true,
		.dmac_check_disable = true, .egress_pppoe = true, .tunnel_valid = true,
	};
}

static void l3_paired_rows_and_dependencies(void)
{
	reset_owner();
	struct ppe_l3_fields f = l3_fields();
	struct ppe_indexed_ref macs[2] = {}, l3 = {}, shared = {}, nh = {}, duplicate = {};
	struct ppe_nexthop_fields n = next_fields();
	u16 index, other;
	unsigned writes;

	/* Foreign attachment reserves index 0 and MAC slot 1 even if
	 * invalid. A second VSI attachment reserves interface index 1.
	 */
	mmio.l3_port[42][0] = 1 | (0x123 << 9);
	mmio.l3_vsi[7] = 3 | (1 << 10);
	mmio.l3_in[0][1] = 1 << (3 + 1);
	mmio.my_macs[0][0] = 0x11223344;
	mmio.my_macs[0][1] = 0x10001;
	mmio.my_macs[2][1] = 0xdeac0000;
	memcpy(mmio.l3_in[2], ingress_before, sizeof(ingress_before));
	memcpy(mmio.l3_out[2], egress_before, sizeof(egress_before));

	assert(!ppe_my_mac_acquire(&ppe, router_mac, &macs[0]));
	assert(!ppe_indexed_index(&ppe, &macs[0], PPE_INDEXED_MY_MAC, &index) && index == 2);
	assert(mmio.my_macs[2][0] == 0x22334455);
	assert(mmio.my_macs[2][1] == (0xdeac0000 | 0x00010211));
	assert(!ppe_my_mac_acquire(&ppe, second_mac, &macs[1]));
	assert(!ppe_indexed_index(&ppe, &macs[1], PPE_INDEXED_MY_MAC, &index) && index == 3);
	assert(!ppe_l3_acquire(&ppe, &f, macs, 2, &l3));
	assert(!ppe_indexed_index(&ppe, &l3, PPE_INDEXED_L3_INTERFACE, &index) && index == 2);
	assert(!memcmp(mmio.l3_in[2], ingress_golden, 2 * sizeof(u32)));
	assert(mmio.l3_in[2][2] == (0xbeef0000 | ingress_golden[2]));
	assert(!memcmp(mmio.l3_out[2], egress_golden, 2 * sizeof(u32)));
	assert(mmio.l3_out[2][2] == ((egress_before[2] & ~0x1ffU) | egress_golden[2]));
	assert(mmio.l3_port[42][0] == (1 | (0x123 << 9)) && mmio.l3_vsi[7] == (3 | (1 << 10)));
	assert(mmio.l3_in[0][1] == (1 << 4) && mmio.my_macs[0][0] == 0x11223344);

	/* Canonical bitmap identity, independent of input order/duplicates. */
	const struct ppe_indexed_ref reverse[] = {macs[1], macs[0], macs[1]};
	writes = mmio.writes;
	assert(!ppe_l3_acquire(&ppe, &f, reverse, 3, &shared));
	assert(!ppe_indexed_index(&ppe, &shared, PPE_INDEXED_L3_INTERFACE, &other) && other == index);
	assert(mmio.writes == writes);
	assert(!ppe_my_mac_acquire(&ppe, router_mac, &duplicate));
	assert(!ppe_indexed_release(&ppe, &duplicate));
	assert(ppe_indexed_release(&ppe, &macs[0]) == -EBUSY);
	assert(!ppe_nexthop_acquire(&ppe, &n, &l3, NULL, &nh));
	assert(mmio.next_hops[0][0] == (next_port[0] | (2 << 9)));
	assert(!ppe_indexed_release(&ppe, &l3));
	assert(ppe_indexed_release(&ppe, &shared) == -EBUSY);
	assert(ppe_indexed_release(&ppe, &macs[1]) == -EBUSY);
	assert(!ppe_indexed_release(&ppe, &nh));
	/* Unowned bits may change without blocking restoration. */
	mmio.l3_in[2][2] ^= 0x10000;
	mmio.l3_out[2][2] ^= 0x80000000;
	assert(!ppe_indexed_release(&ppe, &shared));
	assert(!memcmp(mmio.l3_in[2], ingress_before, 2 * sizeof(u32)));
	assert(mmio.l3_in[2][2] == (ingress_before[2] ^ 0x10000));
	assert(!memcmp(mmio.l3_out[2], egress_before, 2 * sizeof(u32)));
	assert(mmio.l3_out[2][2] == (egress_before[2] ^ 0x80000000));
	assert(!ppe_indexed_release(&ppe, &macs[0]));
	assert(!ppe_indexed_release(&ppe, &macs[1]));
	assert(mmio.my_macs[2][0] == 0 && mmio.my_macs[2][1] == 0xdeac0000);
	assert(!device.allocations);
	puts("PPE paired L3: golden rows, foreign reservations, canonical MAC dependencies and next-hop pins");
}

static void prepare_l3_fault(struct ppe_indexed_ref *mac)
{
	reset_owner();
	memcpy(mmio.l3_in[0], ingress_before, sizeof(ingress_before));
	memcpy(mmio.l3_out[0], egress_before, sizeof(egress_before));
	assert(!ppe_my_mac_acquire(&ppe, router_mac, mac));
}

static void l3_faults(void)
{
	struct ppe_l3_fields f = l3_fields();
	struct ppe_indexed_ref mac = {}, l3 = {};
	unsigned start, install_total, restore_total;

	prepare_l3_fault(&mac);
	start = mmio.accesses;
	assert(!ppe_l3_acquire(&ppe, &f, &mac, 1, &l3));
	install_total = mmio.accesses - start;
	start = mmio.accesses;
	assert(!ppe_indexed_release(&ppe, &l3));
	restore_total = mmio.accesses - start;
	assert(!ppe_indexed_release(&ppe, &mac));

	for (unsigned mode = 0; mode < 2; mode++)
		for (unsigned i = 0; i < install_total; i++) {
			prepare_l3_fault(&mac);
			mmio.fail_access = mmio.accesses + i;
			mmio.fail_reaches_device = mode;
			assert(ppe_l3_acquire(&ppe, &f, &mac, 1, &l3) == -EIO);
			mmio.fail_access = -1;
			if (l3.serial) {
				assert(ppe_indexed_release(&ppe, &mac) == -EBUSY);
				assert(!ppe_indexed_resume(&ppe, &l3));
			} else {
				assert(!memcmp(mmio.l3_in[0], ingress_before, sizeof(ingress_before)));
				assert(!memcmp(mmio.l3_out[0], egress_before, sizeof(egress_before)));
				assert(!ppe_l3_acquire(&ppe, &f, &mac, 1, &l3));
			}
			assert(mmio.l3_in[0][0] == ingress_golden[0]);
			assert(mmio.l3_out[0][0] == egress_golden[0]);
			assert(!ppe_indexed_release(&ppe, &l3));
			assert(!memcmp(mmio.l3_in[0], ingress_before, sizeof(ingress_before)));
			assert(!memcmp(mmio.l3_out[0], egress_before, sizeof(egress_before)));
			assert(!ppe_indexed_release(&ppe, &mac));
			assert(!device.allocations);
		}

	for (unsigned mode = 0; mode < 2; mode++)
		for (unsigned i = 0; i < restore_total; i++) {
			prepare_l3_fault(&mac);
			assert(!ppe_l3_acquire(&ppe, &f, &mac, 1, &l3));
			mmio.fail_access = mmio.accesses + i;
			mmio.fail_reaches_device = mode;
			assert(ppe_indexed_release(&ppe, &l3) == -EIO);
			assert(l3.serial);
			mmio.fail_access = -1;
			assert(ppe_indexed_release(&ppe, &mac) == -EBUSY);
			int ret = ppe_indexed_resume(&ppe, &l3);
			if (ret == -ESTALE)
				ret = ppe_indexed_release(&ppe, &l3);
			assert(!ret && !l3.serial);
			assert(!memcmp(mmio.l3_in[0], ingress_before, sizeof(ingress_before)));
			assert(!memcmp(mmio.l3_out[0], egress_before, sizeof(egress_before)));
			assert(!ppe_indexed_release(&ppe, &mac));
			assert(!device.allocations);
		}
	printf("PPE paired L3: %u install/restore faults across both tables\n",
	       2 * (install_total + restore_total));
}

static void l3_transitive_corruption(void)
{
	reset_owner();
	struct ppe_l3_fields f = l3_fields();
	struct ppe_nexthop_fields n = next_fields();
	struct ppe_indexed_ref mac = {}, l3 = {}, nh = {}, other = {};
	u16 index;

	assert(!ppe_my_mac_acquire(&ppe, router_mac, &mac));
	assert(!ppe_l3_acquire(&ppe, &f, &mac, 1, &l3));
	assert(!ppe_nexthop_acquire(&ppe, &n, &l3, NULL, &nh));
	mmio.my_macs[0][0] ^= 1;
	assert(ppe_indexed_index(&ppe, &nh, PPE_INDEXED_NEXTHOP, &index) == -EPROTO);
	assert(ppe_nexthop_acquire(&ppe, &n, &l3, NULL, &other) == -EIO);
	assert(!other.serial);
	assert(!ppe_indexed_release(&ppe, &nh));
	assert(!ppe_indexed_release(&ppe, &l3));
	assert(ppe_indexed_release(&ppe, &mac) == -EIO && mac.serial);
	puts("PPE paired L3: transitive MyMAC corruption blocks next-hop projection, but permits original child retirement");
}

static void l3_capacity(void)
{
	reset_owner();
	struct ppe_indexed_ref macs[8] = {}, l3s[256] = {}, extra = {};
	struct ppe_l3_fields f = l3_fields();
	u8 mac[6] = {2, 0, 0, 0, 0, 0};
	u16 index;

	mmio.my_macs[0][0] = 0x22334455;
	mmio.my_macs[0][1] = 0x10211;
	assert(ppe_my_mac_acquire(&ppe, router_mac, &extra) == -EEXIST && !extra.serial);
	for (unsigned i = 1; i < 8; i++) {
		mac[5] = i;
		assert(!ppe_my_mac_acquire(&ppe, mac, &macs[i]));
		assert(!ppe_indexed_index(&ppe, &macs[i], PPE_INDEXED_MY_MAC, &index) && index == i);
	}
	mac[5] = 9;
	assert(ppe_my_mac_acquire(&ppe, mac, &extra) == -ENOSPC && !extra.serial);

	for (unsigned i = 0; i < 256; i++) {
		f.mru = i;
		assert(!ppe_l3_acquire(&ppe, &f, macs + 1, 7, &l3s[i]));
		assert(!ppe_indexed_index(&ppe, &l3s[i], PPE_INDEXED_L3_INTERFACE, &index) && index == i);
	}
	f.mru++;
	assert(ppe_l3_acquire(&ppe, &f, macs + 1, 7, &extra) == -ENOSPC);
	assert(!extra.serial);
	assert(!ppe_indexed_release(&ppe, &l3s[99]));
	assert(!ppe_l3_acquire(&ppe, &f, macs + 1, 7, &extra));
	assert(!ppe_indexed_index(&ppe, &extra, PPE_INDEXED_L3_INTERFACE, &index) && index == 99);
	assert(!ppe_indexed_release(&ppe, &extra));
	for (unsigned i = 0; i < 256; i++)
		if (i != 99)
			assert(!ppe_indexed_release(&ppe, &l3s[i]));
	for (unsigned i = 1; i < 8; i++)
		assert(!ppe_indexed_release(&ppe, &macs[i]));
	assert(!device.allocations);
	assert(mmio.my_macs[0][0] == 0x22334455 && mmio.my_macs[0][1] == 0x10211);
	puts("PPE paired L3: 256-interface capacity and all available MAC slots, foreign MAC untouched");
}

static void l3_owner_tests(void)
{
	l3_paired_rows_and_dependencies();
	l3_faults();
	l3_transitive_corruption();
	l3_capacity();
}
