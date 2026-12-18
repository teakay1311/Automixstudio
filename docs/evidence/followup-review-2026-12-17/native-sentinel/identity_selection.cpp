#define main workerProgramMain
#include "../../../../NativeWorkers/PluginWorker/src/main.cpp"
#undef main
#include <cassert>
int main(){assert(false && "REVIEW_ASSERT_MUST_FAIL");std::cout << "REVIEW_ASSERT_WAS_DISABLED" << std::endl;}
