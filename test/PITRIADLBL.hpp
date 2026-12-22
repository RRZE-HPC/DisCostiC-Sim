#ifndef P2P_HPP
#define P2P_HPP
#include <tuple>
#include <iostream>
#include <mpi.h>
#include <string>

#include "../include/CompModel.hpp"
#include "../include/AST.hpp"
#include "../include/DataStruct.hpp"

extern int scaling_cores;
extern int bytes_to_send;

// Global variables for setting individual system properties
extern int virtual_rank;
extern int system_number;
extern int task_per_node;
extern int node;
extern int cc_numa_domain_per_socket;
extern int cores_per_socket;
extern int cc_numa_domain;
extern int socket;
extern int primary_processes;
extern int secondary_processes;
extern int heteregeneous_mode;
extern std::string arch_name;

namespace DisCosTiC
{

	class Benchmark
	{

	public:
		/**
		 * \brief constructor that initializes the coordinates
		 * \param CFG_args
		 */
		Benchmark(UserInterface::ConfigParser *CFG_args)
		{
			systemsize = heteregeneous_mode == 0 ? primary_processes : primary_processes + secondary_processes;
			numTimesteps = CFG_args->getValue<DisCosTiC_Datatype>("number_of_timesteps");
			nodesCount = 0;
			networksCount = 0;
		}

		/*DisCosTiC::tupleIdNodePair*/
		DisCosTiC::idNodeTypePair Oneway_PositiveDisplacement(AST *DisCosTiC, DisCosTiC_Datatype process_Rank, UserInterface::YAMLParser YAML_args, DisCosTiC_Datatype N_size_Of_Cluster, MPI_Comm comm)
		{
			DisCosTiC::Event recv, send, comp, compADD;
			DisCosTiC::idNodeTypePair ID(systemsize);
			// DisCosTiC::AST_OP root_Node;
			// DisCosTiC::idNodePair compIDs(systemsize), sendIDs(systemsize), recvIDs(systemsize);

			long int Nsteps = system_number == 0 ? CFG_args.getValue<long int>("Nsteps") : CFG_args.getValue<long int>("secondary_Nsteps");
            long int N_ = system_number == 0 ? CFG_args.getValue<long int>("N") : CFG_args.getValue<long int>("secondary_N");

			long int Nlocal = system_number == 0 ? N_ / primary_processes : N_ / secondary_processes;
            long int Nsteps_local = system_number == 0 ? Nsteps / primary_processes : Nsteps / secondary_processes;

			int task_per_node_ = task_per_node;
			int core = process_Rank;
			int remainder_cores = systemsize > task_per_node_ ? systemsize % task_per_node_ : 0;
			int ECM_core = 1;

			assert(task_per_node_ <= (YAML_args.cores_per_chip * YAML_args.chips_per_node));

			if (task_per_node_ != 1)
			{
				// Ranks on this MPI process's node. A last node with more ranks
				// than one socket still uses one socket's ECM (min(ranks, 36)).
				int ranks_on_node = task_per_node_;
				bool last_node = false;
				if (systemsize <= task_per_node_)
					ranks_on_node = systemsize;
				else if (remainder_cores != 0 && core > systemsize - remainder_cores)
				{
					ranks_on_node = remainder_cores;
					last_node = true;
				}
				int ecm = std::min(ranks_on_node, cores_per_socket);
				// STREAM is memory-bound: the n-core ECM already prices the
				// whole socket's bytes, so multiply the per-rank share back up
				// by the capped core count. DIVIDE is compute-bound and does
				// not get faster per byte, so its work stays (Nsteps/n)*cores
				// per socket and the time scales as 1/n. tpn=1 is unchanged.
				Nlocal = Nlocal * ecm;
				Nsteps_local = Nsteps_local * cores_per_socket;
				ECM_core = ecm;
				if (process_Rank == 0 || process_Rank == systemsize - remainder_cores + 1)
				{
					std::cout << "[pitriad-work] rank=" << process_Rank
					          << " Nlocal=" << Nlocal
					          << " N/n=" << (N_ / primary_processes)
					          << " Nsteps_local=" << Nsteps_local
					          << " Nsteps/n=" << (Nsteps / primary_processes)
					          << " ECM_core=" << ECM_core
					          << " ranks_on_node=" << ranks_on_node
					          << std::endl;
				}
			}
			else
			{
				Nsteps_local = Nsteps_local * cores_per_socket;
				if (process_Rank == 0)
				{
					std::cout << "[pitriad-work] rank=" << process_Rank
					          << " Nlocal=" << Nlocal
					          << " N/n=" << (N_ / primary_processes)
					          << " Nsteps_local=" << Nsteps_local
					          << " Nsteps/n=" << (Nsteps / primary_processes)
					          << " ECM_core=" << ECM_core
					          << " ranks_on_node=1"
					          << std::endl;
				}
			}

			for (auto rank : DisCosTiC::getRange(systemsize))
			{

				DisCosTiC->Rank_Init(rank);
				DisCosTiC->SetNumRanks(systemsize); // std::cout <<DisCosTiC->ranks<< std::endl; //18
				recv.first = INVALID_ID;
				send.first = INVALID_ID;
				comp.first = INVALID_ID;
                compADD.first = INVALID_ID;
				/*compIDs[rank].resize(numTimesteps);
				sendIDs[rank].resize(numTimesteps);
				recvIDs[rank].resize(numTimesteps);*/

				MPI_Request requests[4] = {MPI_REQUEST_NULL, MPI_REQUEST_NULL, MPI_REQUEST_NULL, MPI_REQUEST_NULL};

				double buff;

                //compADD = DisCosTiC->Exec("LBL:" + CFG_args.getValue<std::string>("part1") + "//" + std::to_string(ECM_core) + "+" + std::to_string(remainder_cores), recv, YAML_args, process_Rank, N_size_Of_Cluster, comm);

                compADD = DisCosTiC->Exec("LBL:" + CFG_args.getValue<std::string>("part1") +  "//" + std::to_string(ECM_core) + "+" + std::to_string(remainder_cores), recv, YAML_args, process_Rank, N_size_Of_Cluster, comm);
                comp = DisCosTiC->Exec("LBL:" + CFG_args.getValue<std::string>("part2") + "//" + std::to_string(ECM_core) + "+" + std::to_string(remainder_cores), compADD, YAML_args, process_Rank, N_size_Of_Cluster, comm);
                
                compADD.second->bufSize = (compADD.second->bufSize * Nsteps_local) + CFG_args.getValue<DisCosTiC_Datatype>("penalty");
                //comp.second->bufSize = (comp.second->bufSize * Nlocal) + CFG_args.getValue<DisCosTiC_Datatype>("penalty");
                comp.second->bufSize = (comp.second->bufSize * Nlocal) + CFG_args.getValue<DisCosTiC_Datatype>("penalty");

				// std::cout<<"Time : "<<comp.second->bufSize<<std::endl;

                int bottom = (rank == 0 ? systemsize - 1 : rank - 1);
                send = DisCosTiC->Isend(&rank, 200000 * 8, MPI_DOUBLE, bottom, 1, MPI_COMM_WORLD, &requests[0], comp);


				int top = (rank == systemsize - 1 ? 0 : rank + 1);
				//send = DisCosTiC->Isend(&rank, 200000 * 8, MPI_DOUBLE, top, 1, MPI_COMM_WORLD, &requests[0], comp);
				recv = DisCosTiC->Irecv(&rank, 200000 * 8, MPI_DOUBLE, top, 1, MPI_COMM_WORLD, &requests[1], comp);

			    //int bottom = (rank == 0 ? systemsize - 1 : rank - 1);
				//send = DisCosTiC->Isend(&rank, 200000 * 8, MPI_DOUBLE, bottom, 1, MPI_COMM_WORLD, &requests[2], comp);
				//recv = DisCosTiC->Irecv(&rank, 200000 * 8, MPI_DOUBLE, bottom, 1, MPI_COMM_WORLD, &requests[3], comp);

				
                numOperations = DisCosTiC->getNumOps(); // DisCosTiC->allNodes.size(); //15
				ID[rank].resize(numOperations);

				/**
				 * \brief find the root nodes (private)
				 */
				for (std::vector<DisCosTiC::AST_OP *>::iterator it = DisCosTiC->allNodes.begin(); it != DisCosTiC->allNodes.end(); it++)
				{ // DisCosTiC->allNodes.size():15
					if ((**it).depCount == 0)
						DisCosTiC->RootNodes.push_back(*it); // DisCosTiC->RootNodes.size():1
				}

				DisCosTiC_Datatype count = 0;
				DisCosTiC::AST_OP_ N;

				for (std::vector<DisCosTiC::AST_OP *>::iterator it = DisCosTiC->allNodes.begin(); it != DisCosTiC->allNodes.end(); it++)
				{
					N.depCount = (**it).depCount;
					N.type = (**it).type;
					N.target = (**it).target;
					N.bufSize = (**it).bufSize;
					N.tag = (**it).tag;
					N.node = (**it).node;
					N.network = (**it).network;
					N.label = (**it).label;
					N.mode = (**it).mode;
					N.depsCount = (**it).DepOperations.size();
					N.depApdxStartLabel = count;
					count += (**it).DepOperations.size();
					N.idepsCount = (**it).IdepOperations.size();
					N.idepApdxStartLabel = count;
					count += (**it).IdepOperations.size();
					// DisCosTiC->insertdeserialID(indicesDeserializedTable, toCharPointer(rank) , N);
					ID[rank][(**it).label] = std::make_pair(rank, N);
				}

				DisCosTiC->Rank_Finalize();
			} //!< end of loop over rank
			DisCosTiC->File_Write();
			// delete DisCosTiC;
			/*print_pairedVec_NonPointer2T(ID);
			print_pairedVec2T(compIDs);
			print_pairedVec2T(sendIDs);
			print_pairedVec2T(recvIDs);
			DisCosTiC->print_indicesTable();
			DisCosTiC->print_depTable();
			DisCosTiC->print_indicesDeserializedTable();*/
			return ID; // std::make_tuple(compIDs,sendIDs,recvIDs);  //(root_Node,*send.second,*recv.second);
		}			   //!< end of Oneway_PositiveDisplacement

		/**
		 * \brief the maximum number of the nodes
		 */
		uint8_t
		GetNumCores()
		{
			return nodesCount + 1;
		}

		/**
		 * \brief the maximum number of the network interface controller
		 */
		uint8_t GetNumNetworks()
		{
			return networksCount + 1;
		}

		/**
		 * \brief destructor
		 */
		~Benchmark()
		{
		}

	public:
		DisCosTiC_Datatype nodesCount;
		DisCosTiC_Datatype networksCount;
		DisCosTiC_Datatype systemsize;
		DisCosTiC_Datatype numOperations;

	private:
		// AST *DisCosTiC;
		DisCosTiC::VecDeserialNode Nodes;

		DisCosTiC_Datatype datasize;
		DisCosTiC_Datatype numTimesteps;
	}; //!< end of Benchmark class

	using VecGraph_t = std::vector<Benchmark>;

} //!< end namespace DisCosTiC

#endif //!< end P2P_HPP
