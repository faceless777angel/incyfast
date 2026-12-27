#pragma once
long long VeyaStart(const char *link);
void VeyaStop(void);
int VeyaSubmit(long long serial, const void *packets, int size);
int VeyaReceive(long long serial, void *packets, int capacity);
