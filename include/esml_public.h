#ifndef ESML_PUBLIC_H
#define ESML_PUBLIC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t esml_public_abi_version(void);
char*    esml_public_version(void);
char*    esml_public_allowed_fluids(void);
char*    esml_public_check(const uint8_t* src_ptr, size_t src_len);
char*    esml_public_fmt(const uint8_t* src_ptr, size_t src_len, int32_t to_xml);
char*    esml_public_run(const uint8_t* src_ptr, size_t src_len, const uint8_t* task_ptr, size_t task_len);
char*    esml_public_props_tp(const uint8_t* prop_ptr, size_t prop_len, const uint8_t* fluid_ptr, size_t fluid_len, double T, double p);
char*    esml_public_props_tx(const uint8_t* prop_ptr, size_t prop_len, const uint8_t* fluid_ptr, size_t fluid_len, double T, double x);
void     esml_public_free_string(char* ptr);

#ifdef __cplusplus
}
#endif

#endif /* ESML_PUBLIC_H */
