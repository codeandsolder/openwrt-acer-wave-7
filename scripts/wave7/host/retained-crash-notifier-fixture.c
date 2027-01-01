// SPDX-License-Identifier: GPL-2.0-only
/* Model only the reporter's kernel primitives. No device or work is started. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>

#include "reporter.h"

struct rproc {
	struct {
		void *parent;
	} dev;
	const char *name;
	bool deleting;
	bool recovery_disabled;
	int crash_handler_lock;
	int crash_handler;
	unsigned int notified;
	unsigned int queued;
};

static struct rproc *reporting;
static unsigned int null_reports;

#define ARRAY_SIZE(array) (sizeof(array) / sizeof((array)[0]))
#define READ_ONCE(value) (value)
#define EXPORT_SYMBOL(symbol)
#define EXPORT_SYMBOL_GPL(symbol)
#define pr_err(...) (++null_reports)
#define dev_err(dev, format, name, reason) assert(reason)
#define spin_lock_irqsave(lock, flags) do { \
	assert(!*(lock)); \
	*(lock) = 1; \
	(flags) = 0; \
} while (0)
#define spin_unlock_irqrestore(lock, flags) do { \
	assert(*(lock) && !(flags)); \
	*(lock) = 0; \
} while (0)
#define pm_stay_awake(parent) assert((parent) == reporting)

static void queue_work(void *wq, int *work)
{
	assert(!wq && work == &reporting->crash_handler);
	assert(reporting->crash_handler_lock);
	reporting->queued++;
}

#ifdef CONFIG_QCOM_Q6V5_MPD_RETAINED
_Static_assert(RPROC_RETAINED_CRASH_NOTIFIER == 1, "incorrect provider ABI");

#define NOTIFY_DONE 0

struct notifier_block {
	int (*call)(struct notifier_block *, unsigned long, void *);
};

#define ATOMIC_NOTIFIER_HEAD(name) struct notifier_block *name

static int atomic_notifier_chain_register(struct notifier_block **chain,
					  struct notifier_block *nb)
{
	assert(!*chain || *chain == nb);
	if (*chain)
		return -EEXIST;
	*chain = nb;
	return 0;
}

static int atomic_notifier_chain_unregister(struct notifier_block **chain,
					    struct notifier_block *nb)
{
	if (*chain != nb)
		return -ENOENT;
	*chain = NULL;
	return 0;
}

static void atomic_notifier_call_chain(struct notifier_block **chain,
				       unsigned long action, void *data)
{
	if (*chain)
		assert((*chain)->call(*chain, action, data) == NOTIFY_DONE);
}

static enum rproc_crash_type expected_type;
static struct rproc *watched;

static int observe(struct notifier_block *nb, unsigned long action, void *data)
{
	assert(nb && data == reporting && action == (unsigned long)expected_type);
	assert(reporting->crash_handler_lock);
	assert(reporting->notified == reporting->queued);
	if (data == watched)
		assert(reporting->recovery_disabled);
	reporting->notified++;
	return NOTIFY_DONE;
}
#elif defined(RPROC_RETAINED_CRASH_NOTIFIER)
#error Ordinary kernels must not expose the retained notifier ABI
#endif

static void *rproc_recovery_wq;

#include "reporter.c"

static void report(struct rproc *rproc, enum rproc_crash_type type)
{
	reporting = rproc;
#ifdef CONFIG_QCOM_Q6V5_MPD_RETAINED
	expected_type = type;
#endif
	rproc_report_crash(rproc, type);
	assert(!rproc->crash_handler_lock);
}

int main(void)
{
	struct rproc retained = { .name = "same name", .recovery_disabled = true };
	struct rproc other = { .name = "same name" };

	retained.dev.parent = &retained;
	other.dev.parent = &other;

#ifdef CONFIG_QCOM_Q6V5_MPD_RETAINED
	struct notifier_block listener = { .call = observe };

	watched = &retained;
	assert(rproc_register_retained_crash_notifier(&listener) == 0);
	assert(rproc_register_retained_crash_notifier(&listener) == -EEXIST);
#endif
	rproc_report_crash(NULL, RPROC_FATAL_ERROR);
	assert(null_reports == 1);
	retained.deleting = true;
	report(&retained, RPROC_FATAL_ERROR);
	assert(!retained.notified && !retained.queued);

	retained.deleting = false;
	report(&retained, RPROC_FATAL_ERROR);
	report(&retained, RPROC_WATCHDOG);
	report(&other, RPROC_MMUFAULT);
	assert(retained.queued == 2 && other.queued == 1);
#ifdef CONFIG_QCOM_Q6V5_MPD_RETAINED
	assert(retained.notified == 2 && other.notified == 1);
	assert(rproc_unregister_retained_crash_notifier(&listener) == 0);
	assert(rproc_unregister_retained_crash_notifier(&listener) == -ENOENT);
#else
	assert(!retained.notified && !other.notified);
#endif
	report(&retained, RPROC_WATCHDOG);
	assert(retained.queued == 3 && retained.notified < retained.queued);
	return 0;
}
