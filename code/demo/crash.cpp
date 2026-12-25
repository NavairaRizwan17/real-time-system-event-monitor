// Causes a REAL segmentation fault, so the kernel writes a segfault line
// to the system log.   Compile: g++ demo/crash.cpp -o demo/crash
#include <iostream>
using namespace std;

int main()
{
    volatile int *p = nullptr;          // address 0 is not mapped for this process
    cout << "Writing to address 0..." << endl;
    *p = 10;                            // MMU raises a fault, kernel sends SIGSEGV
    return 0;
}
