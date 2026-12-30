`cgroupCpusFrom` refuses a cgroup path whose `..` climbs out of the cgroup root or the cgroup mount.
A `..` that stays inside that root is resolved.
