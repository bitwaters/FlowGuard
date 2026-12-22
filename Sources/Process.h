#include <libproc.h>
#include <stdint.h>
#include <sys/sysctl.h>
#include <errno.h>

// Some system services expose their path but deny PROC_PIDTBSDINFO.
// A public kernel snapshot can still confirm the exact birth and both UIDs.
// Missing or incomplete metadata never grants permission to stop anything.
static inline uint64_t fg_birth(int pid,uint32_t *uid,uint32_t *ruid,int *parent) {
    if (pid <= 1) return 0;
    struct proc_bsdinfo b = {0};
    if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&b,sizeof(b)) == sizeof(b) &&
        b.pbi_pid == (uint32_t)pid && b.pbi_status != SZOMB) {
        *uid=b.pbi_uid; *ruid=b.pbi_ruid; *parent=(int)b.pbi_ppid;
        return b.pbi_start_tvsec*1000000ULL+b.pbi_start_tvusec;
    }
    int key[] = {CTL_KERN,KERN_PROC,KERN_PROC_PID,pid};
    struct kinfo_proc k={0};
    size_t bytes=sizeof(k);
    if (sysctl(key,4,&k,&bytes,NULL,0) || bytes!=sizeof(k) ||
        k.kp_proc.p_pid!=pid || k.kp_proc.p_stat==SZOMB ||
        k.kp_proc.p_starttime.tv_sec<=0) return 0;
    *uid=k.kp_eproc.e_ucred.cr_uid; *ruid=k.kp_eproc.e_pcred.p_ruid;
    *parent=k.kp_eproc.e_ppid;
    return k.kp_proc.p_starttime.tv_sec*1000000ULL+k.kp_proc.p_starttime.tv_usec;
}
static inline int fg_gone(int pid) {
    if (pid<=1) return 0;
    int key[] = {CTL_KERN,KERN_PROC,KERN_PROC_PID,pid};
    struct kinfo_proc k={0}; size_t size=sizeof(k);
    if (sysctl(key,4,&k,&size,NULL,0)) return errno==ESRCH;
    return size==0 || (size==sizeof(k) && k.kp_proc.p_pid==pid && k.kp_proc.p_stat==SZOMB);
}
static inline uint64_t fg_process(int pid, char *buf, int capacity) {
    if (proc_pidpath(pid, buf, capacity) <= 0) buf[0] = 0;
    uint32_t uid,ruid;
    int parent;
    return fg_birth(pid,&uid,&ruid,&parent);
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
    uint32_t real=0;
    return start>0 && fg_birth(pid,uid,&real,parent)==start && *uid==real;
}

// One same-user process table snapshot. Never inspect arguments or environment.
#include <stdlib.h>
#include <unistd.h>
struct fg_process_name { int pid; int parent; uint64_t start; char name[32]; };
static inline int fg_snapshot(struct fg_process_name *out, int limit, int system) {
    int key[] = {CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)getuid()};
    if (system) { key[2] = KERN_PROC_ALL; key[3] = 0; }
    size_t bytes = 0;
    if (sysctl(key,4,NULL,&bytes,NULL,0) || bytes > 32*1024*1024) return 0;
    bytes += sizeof(struct kinfo_proc)*32;
    struct kinfo_proc *p = malloc(bytes);
    if (!p) return 0;
    int written = 0;
    if (!sysctl(key,4,p,&bytes,NULL,0)) {
        for (size_t i=0;i<bytes/sizeof(*p) && written<limit;i++) {
            if (p[i].kp_proc.p_pid <= 1 || p[i].kp_proc.p_stat==SZOMB) continue;
            if (system && p[i].kp_eproc.e_ucred.cr_uid!=getuid() && p[i].kp_eproc.e_ucred.cr_uid!=0) continue;
            out[written].pid = p[i].kp_proc.p_pid;
            out[written].parent = p[i].kp_eproc.e_ppid;
            const struct timeval start = p[i].kp_proc.p_starttime;
            out[written].start = start.tv_sec * 1000000ULL + start.tv_usec;
            size_t n = strnlen(p[i].kp_proc.p_comm,sizeof(p[i].kp_proc.p_comm));
            if (n >= sizeof(out[written].name)) n=sizeof(out[written].name)-1;
            memcpy(out[written].name,p[i].kp_proc.p_comm,n);
            out[written++].name[n]=0;
        }
    }
    free(p);
    return written;
}

static inline int fg_names(struct fg_process_name *out, int limit) {
    return fg_snapshot(out,limit,0);
}
