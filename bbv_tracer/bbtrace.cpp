/*BEGIN_LEGAL 
Intel Open Source License 

Copyright (c) 2002-2012 Intel Corporation. All rights reserved.
 
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

Redistributions of source code must retain the above copyright notice,
this list of conditions and the following disclaimer.  Redistributions
in binary form must reproduce the above copyright notice, this list of
conditions and the following disclaimer in the documentation and/or
other materials provided with the distribution.  Neither the name of
the Intel Corporation nor the names of its contributors may be used to
endorse or promote products derived from this software without
specific prior written permission.
 
THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE INTEL OR
ITS CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
END_LEGAL */
/* ===================================================================== */
/*
  @ORIGINAL_AUTHOR: Robert Muth
  MODIFIED: Outputs SimPoint FV format (T: lines) directly instead of
            raw block ID trace, eliminating the need for a post-processing
            conversion step before running SimPoint.
*/

/* ===================================================================== */
/*! @file
 *  PIN tool for collecting Basic Block Vectors in SimPoint FV format.
 *  Outputs one T: line per interval containing sparse block execution counts.
 *  Use -interval to set the instruction interval size (default 100M).
 */

 #include <map>
 #include <iostream>
 #include <fstream>
 #include <string.h>
 #include <unistd.h>
 
 #include "pin.H"
 #include "instlib.H"
 
 using namespace std;
 using namespace INSTLIB;
 
 #define MAX_THREADS 256
 #define MAX_IMAGES 250
 
 /* ===================================================================== */
 /* Image info tracking                                                     */
 /* ===================================================================== */
 
 class IMG_INFO
 {
   public:
     IMG_INFO(IMG img);
     INT32 Id() { return _imgId; }
     CHAR *Name() { return _name; }
     ADDRINT LowAddress() { return _low_address; }
     static INT32 _currentImgId;
 
   private:
     CHAR *_name;
     ADDRINT _low_address;
     INT32 _imgId;
 };
 
 IMG_INFO *img_info[MAX_IMAGES];
 INT32 IMG_INFO::_currentImgId = 1;
 
 IMG_INFO::IMG_INFO(IMG img) : _imgId(_currentImgId)
 {
     _name = (CHAR *)calloc(strlen(IMG_Name(img).c_str()) + 1, 1);
     strcpy(_name, IMG_Name(img).c_str());
     _low_address = IMG_LowAddress(img);
 }
 
 UINT32 FindImgInfoId(IMG img)
 {
     if (!IMG_Valid(img))
         return 0;
     ADDRINT low_address = IMG_LowAddress(img);
     for (UINT32 i = IMG_INFO::_currentImgId - 1; i >= 1; i--)
     {
         if (img_info[i]->LowAddress() == low_address)
             return i;
     }
     return 0;
 }
 
 /* ===================================================================== */
 /* Block tracking                                                          */
 /* ===================================================================== */
 
 class BLOCK_KEY
 {
     friend bool operator<(const BLOCK_KEY &p1, const BLOCK_KEY &p2);
 
   public:
     BLOCK_KEY(ADDRINT s, ADDRINT e, USIZE z) : _start(s), _end(e), _size(z) {}
     BOOL IsPoint() const { return (_start - _end) == 1; }
     ADDRINT Start() const { return _start; }
     ADDRINT End() const { return _end; }
     USIZE Size() const { return _size; }
 
   private:
     const ADDRINT _start;
     const ADDRINT _end;
     const USIZE _size;
 };
 
 class BLOCK
 {
   public:
     BLOCK(const BLOCK_KEY &key, INT32 instructionCount, IMG img);
     INT32 StaticInstructionCount() const { return _staticInstructionCount; }
     INT32 Id() const { return _id; }
 
   private:
     static INT32 _currentId;
     const INT32 _staticInstructionCount;
     const INT32 _id;
     const BLOCK_KEY _key;
 };
 
 INT32 BLOCK::_currentId = 1;
 
 BLOCK::BLOCK(const BLOCK_KEY &key, INT32 instructionCount, IMG img)
     : _staticInstructionCount(instructionCount),
       _id(_currentId++),
       _key(key)
 {
 }
 
 typedef pair<BLOCK_KEY, BLOCK *> BLOCK_PAIR;
 typedef multimap<BLOCK_KEY, BLOCK *> BLOCK_MAP;
 
 static BLOCK_MAP block_map;
 static UINT32 Pid;
 
 /* ===================================================================== */
 /* Per-thread profile: interval state                                      */
 /* ===================================================================== */
 
 class PROFILE
 {
   public:
     PROFILE()
         : GlobalInstructionCount(0),
           IntervalInstructionCount(0),
           IntervalIndex(0)
     {}
 
     ofstream BbFile;
     INT64 GlobalInstructionCount;
     INT64 IntervalInstructionCount;
     INT64 IntervalIndex;
 
     // Sparse block count map for current interval: block_id -> count
     map<INT32, INT64> IntervalBlockCounts;
 
     // Emit current interval as a T: line and reset
     VOID EmitInterval()
     {
         if (IntervalBlockCounts.empty())
             return;
 
         BbFile << "T";
         for (auto &kv : IntervalBlockCounts)
         {
             BbFile << " :" << dec << kv.first << ":" << kv.second;
         }
         BbFile << " " << endl;
 
         IntervalBlockCounts.clear();
         IntervalInstructionCount = 0;
         IntervalIndex++;
     }
 };
 
 static PROFILE **profiles;
 
 /* ===================================================================== */
 /* Command line switches                                                   */
 /* ===================================================================== */
 
 KNOB<string> KnobOutputFile(KNOB_MODE_WRITEONCE, "pintool",
     "o", "bbtrace.bb", "output file name for SimPoint FV data");
 KNOB<BOOL> KnobPid(KNOB_MODE_WRITEONCE, "pintool",
     "pid", "0", "use PID in output file names");
 KNOB<UINT64> KnobInterval(KNOB_MODE_WRITEONCE, "pintool",
     "interval", "100000000", "instruction interval size for SimPoint (default 100M)");
 
 /* ===================================================================== */
 
 INT32 Usage()
 {
     cerr << "This tool collects Basic Block Vectors in SimPoint FV format.\n"
          << "Output is one T: line per interval for direct use with SimPoint.\n\n";
     cerr << KNOB_BASE::StringKnobSummary() << endl;
     return -1;
 }
 
 bool operator<(const BLOCK_KEY &p1, const BLOCK_KEY &p2)
 {
     if (p1.IsPoint())
         return p1._start < p2._start;
     if (p2.IsPoint())
         return p1._end <= p2._start;
     if (p1._start == p2._start)
         return p1._end < p2._end;
     return p1._start < p2._start;
 }
 
 /* ===================================================================== */
 /* Core instrumentation                                                    */
 /* ===================================================================== */
 
 // Called once per basic block execution
 VOID CountBlock(BLOCK *block, THREADID tid)
 {
     PROFILE *prof = profiles[tid];
     INT32 insCount = block->StaticInstructionCount();
 
     // Accumulate block count for this interval
     prof->IntervalBlockCounts[block->Id()]++;
     prof->IntervalInstructionCount += insCount;
     prof->GlobalInstructionCount += insCount;
 
     // Emit interval when we reach the interval size
     if (prof->IntervalInstructionCount >= (INT64)KnobInterval.Value())
     {
         prof->EmitInterval();
     }
 }
 
 static BLOCK *LookupBlock(BBL bbl)
 {
     BLOCK_KEY key(INS_Address(BBL_InsHead(bbl)), INS_Address(BBL_InsTail(bbl)), BBL_Size(bbl));
     BLOCK_MAP::const_iterator bi = block_map.find(key);
 
     if (bi == block_map.end())
     {
         RTN rtn = INS_Rtn(BBL_InsHead(bbl));
         SEC sec = SEC_Invalid();
         IMG img = IMG_Invalid();
         if (RTN_Valid(rtn))
             sec = RTN_Sec(rtn);
         if (SEC_Valid(sec))
             img = SEC_Img(sec);
         BLOCK *block = new BLOCK(key, BBL_NumIns(bbl), img);
         block_map.insert(BLOCK_PAIR(key, block));
         return block;
     }
     else
     {
         return bi->second;
     }
 }
 
 VOID Trace(TRACE trace, VOID *v)
 {
     for (BBL bbl = TRACE_BblHead(trace); BBL_Valid(bbl); bbl = BBL_Next(bbl))
     {
         BLOCK *block = LookupBlock(bbl);
         INS_InsertCall(BBL_InsTail(bbl), IPOINT_BEFORE,
                        (AFUNPTR)CountBlock,
                        IARG_PTR, block,
                        IARG_THREAD_ID,
                        IARG_END);
     }
 }
 
 /* ===================================================================== */
 /* File management                                                         */
 /* ===================================================================== */
 
 static VOID OpenFile(THREADID tid)
 {
     char num[100];
     if (KnobPid)
         sprintf(num, ".T.%u.%d.bb", (unsigned)Pid, (int)tid);
     else
         sprintf(num, ".T.%d.bb", (int)tid);
     string tname = num;
     profiles[tid]->BbFile.open((KnobOutputFile.Value() + tname).c_str());
 }
 
 VOID Image(IMG img, VOID *v)
 {
     if (!profiles[0]->BbFile.is_open())
         OpenFile(0);
 
     ASSERTX(IMG_INFO::_currentImgId < (MAX_IMAGES - 1));
     img_info[IMG_INFO::_currentImgId] = new IMG_INFO(img);
     IMG_INFO::_currentImgId++;
 }
 
 VOID ThreadStart(THREADID tid, CONTEXT *ctxt, INT32 flags, VOID *v)
 {
     ASSERTX(tid < MAX_THREADS);
     if (!profiles[tid]->BbFile.is_open())
         OpenFile(tid);
 }
 
 VOID ThreadFini(THREADID tid, const CONTEXT *ctxt, INT32 code, VOID *v)
 {
     ASSERTX(profiles[tid]->BbFile.is_open());
     // Emit any remaining partial interval
     profiles[tid]->EmitInterval();
     profiles[tid]->BbFile.close();
 }
 
 VOID Fini(INT32 code, VOID *v)
 {
 }
 
 /* ===================================================================== */
 /* Main                                                                    */
 /* ===================================================================== */
 
 int main(int argc, char *argv[])
 {
     if (PIN_Init(argc, argv))
         return Usage();
 
     profiles = new PROFILE *[MAX_THREADS];
     memset(profiles, 0, MAX_THREADS * sizeof(profiles[0]));
     for (THREADID tid = 0; tid < MAX_THREADS; tid++)
         profiles[tid] = new PROFILE();
 
     Pid = getpid();
 
     PIN_AddThreadStartFunction(ThreadStart, 0);
     PIN_AddThreadFiniFunction(ThreadFini, 0);
     TRACE_AddInstrumentFunction(Trace, 0);
     IMG_AddInstrumentFunction(Image, 0);
     PIN_AddFiniFunction(Fini, 0);
 
     PIN_StartProgram();
 
     return 0;
 }
 
 /* ===================================================================== */
 /* eof */
 /* ===================================================================== */