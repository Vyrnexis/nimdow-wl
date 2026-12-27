/* Stands in for libsystemd/basu in -d:noTray builds: every function sdbus.nim
 * binds, failing (-ENOSYS, or NULL), so sd_bus_open_user fails and newTray
 * returns nil. No sd-bus header: the objects are opaque pointers here. */

#include <errno.h>
#include <stddef.h>

int sd_bus_open_user(void **bus) { return -ENOSYS; }
void sd_bus_close(void *bus) {}
void *sd_bus_unref(void *bus) { return NULL; }
int sd_bus_get_fd(void *bus) { return -ENOSYS; }
int sd_bus_get_events(void *bus) { return -ENOSYS; }
int sd_bus_get_timeout(void *bus, void *usec) { return -ENOSYS; }
int sd_bus_process(void *bus, void **ret) { return -ENOSYS; }
int sd_bus_get_unique_name(void *bus, const char **unique) { return -ENOSYS; }
void *sd_bus_slot_unref(void *slot) { return NULL; }

int sd_bus_call_method_async(void *bus, void **slot, const char *destination, const char *path,
    const char *interface, const char *member, void *callback, void *userdata,
    const char *types, ...) { return -ENOSYS; }
int sd_bus_match_signal_async(void *bus, void **slot, const char *sender, const char *path,
    const char *interface, const char *member, void *callback, void *install_callback,
    void *userdata) { return -ENOSYS; }
int sd_bus_emit_signal(void *bus, const char *path, const char *interface, const char *member,
    const char *types, ...) { return -ENOSYS; }
int sd_bus_emit_properties_changed(void *bus, const char *path, const char *interface,
    const char *name, ...) { return -ENOSYS; }
int sd_bus_reply_method_return(void *call, const char *types, ...) { return -ENOSYS; }

const char *sd_bus_message_get_sender(void *m) { return NULL; }
const char *sd_bus_message_get_path(void *m) { return NULL; }
const char *sd_bus_message_get_member(void *m) { return NULL; }
int sd_bus_message_is_method_error(void *m, const char *name) { return -ENOSYS; }
int sd_bus_message_append(void *m, const char *types, ...) { return -ENOSYS; }
int sd_bus_message_append_strv(void *m, char **l) { return -ENOSYS; }
int sd_bus_message_read(void *m, const char *types, ...) { return -ENOSYS; }
int sd_bus_message_read_array(void *m, char type, const void **p, size_t *size) { return -ENOSYS; }
int sd_bus_message_skip(void *m, const char *types) { return -ENOSYS; }
int sd_bus_message_peek_type(void *m, char *type, const char **contents) { return -ENOSYS; }
int sd_bus_message_enter_container(void *m, char type, const char *contents) { return -ENOSYS; }
int sd_bus_message_exit_container(void *m) { return -ENOSYS; }

int nimdow_watcher_install(void *bus, void **slot, void *userdata) { return -ENOSYS; }
