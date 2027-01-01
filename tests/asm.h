#ifdef __ASSEMBLER__

#define FUNCTION(name) \
    .globl name; \
    .type name, @function; \
    name

#else

__attribute__((format(printf, 1, 2)))
int printf(const char *fmt, ...);
int syscall_a0(int func, ...);

int cpu_delay0(int *array_012);
int cpu_delay1(int *array_012);
int cpu_delay_j0(int *array_012);
int cpu_delay_j1(int *array_012);
int cpu_delay_jr(int *array_012);

void gte_rtps_sf1lm0(unsigned int *out);
void gte_rtps_sf1lm0_nclip(unsigned int *out);

// self-modifying code, the arg is unused
int smc_sw_reg(int *unused);
int smc_sw_reg_k1(int *unused);
int smc_sw_reg_ku(int *unused);
int smc_sw_c(int *unused);
int smc_sw_c_k1(int *unused);
int smc_sw_c_ku(int *unused);
int smc_sh(int *unused);
int smc_sb(int *unused);
int smc_swlr(int *unused);
int smc_swc2(int *unused);
int smc_multi(int *unused);
int smc_many(int *unused);
int smc_toggle(int *unused);
int smc_exec_k1(int *unused);
int smc_self(int *unused);

// dynarec const address handling, the arg is unused
int rom_ptr_load(int *unused);
int rom_ptr_store(int *unused);

// stores with the cache isolated, the arg is unused
int isolated_st(int *unused);

// dynarec load/store groups
int grp_ld_a(const void *p, int *cnt);
int grp_ld_b(const void *p, int *cnt);
void grp_st_a(void *p, int *cnt, unsigned int val);
void grp_st_b(void *p, int *cnt, unsigned int val);
unsigned int grp_c2_a(void *p, int *cnt, unsigned int val);
unsigned int grp_c2_b(void *p, int *cnt, unsigned int val);

#endif // __ASSEMBLY__
