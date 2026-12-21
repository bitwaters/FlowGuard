#include <libproc.h>
#include <stdint.h>
static inline uint64_t fg_process(int pid, char *buf, int capacity) {
    if (proc_pidpath(pid, buf, capacity) <= 0) buf[0] = 0;
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) == sizeof(info))
        return info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec;
    return 0;
}

// UI attribution only. A short-lived or detached process may have no
// observable parent. Only LuLu determines whether the connection is allowed.
#include <string.h>
static inline int fg_terminal_child(int pid,const char *path) {
    for (unsigned n=0;n<32 && pid>1;n++) {
        struct proc_bsdinfo info = {0};
        if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,sizeof(info)) != sizeof(info)) return 0;
        if (info.pbi_ppid <= 1 || info.pbi_ppid == (uint32_t)pid) return 0;
        pid = (int)info.pbi_ppid;
        char buf[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_pidpath(pid,buf,sizeof(buf)) > 0 && strcmp(buf,path)==0) return 1;
    }
    return 0;
}

// Re-read kernel metadata at confirmation. Do not rely on the row's PID alone.
static inline int fg_owner(int pid, uint64_t start, uint32_t *uid, int *parent) {
    struct proc_bsdinfo info = {0};
    if (pid <= 1 || start == 0 ||
        proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,sizeof(info)) != sizeof(info) ||
        info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec != start ||
        info.pbi_uid != info.pbi_ruid) return 0;
    *uid = info.pbi_uid;
    *parent = (int)info.pbi_ppid;
    return 1;
}
